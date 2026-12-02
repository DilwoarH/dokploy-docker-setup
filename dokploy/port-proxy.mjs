// The dokploy-ports service (see docker-compose.yml).
//
// Every few seconds it reads Dokploy's domains from Postgres. For each enabled
// domain whose host is localhost:<port>, with the port in
// APP_PORT_START..APP_PORT_END, it listens on that port and forwards
// connections to the app's container on dokploy-network:
//
//   application                    <appName>:<container port>
//   compose (docker compose)       <appName>-<service>-1:<container port>
//   compose (stack)                <appName>_<service>:<container port>
//
// It forwards raw TCP, so HTTP, websockets and anything else work. Ports are
// published on the host by Docker (the ports: range of this service).
// It also writes the ports in use to /etc/dokploy/local-ports/used.json, which
// the patched domain generator (patch-local-ports.mjs) reads to pick free ports.
import fs from "node:fs";
import http from "node:http";
import net from "node:net";
import os from "node:os";
import { createRequire } from "node:module";

// The Dokploy image ships the `postgres` driver; load it from there.
const postgres = createRequire("/app/package.json")("postgres");

const START = Number(process.env.APP_PORT_START || 8000);
const END = Number(process.env.APP_PORT_END || 8099);
const STATE_DIR = "/etc/dokploy/local-ports";
const INTERVAL_MS = 3000;
const log = (msg) => console.log(`[dokploy-ports] ${msg}`);

const sql = postgres(process.env.DATABASE_URL, { max: 2, onnotice: () => {}, idle_timeout: 60 });

const routes = new Map(); // port -> { host, port, label }
const servers = new Map(); // port -> net.Server
const joinedNetworks = new Set();
let lastError = "";

function listen(port) {
  const server = net.createServer((client) => {
    const route = routes.get(port);
    if (!route) return client.destroy();
    let connected = false;
    const upstream = net.connect(route.port, route.host, () => {
      connected = true;
      client.pipe(upstream);
      upstream.pipe(client);
    });
    upstream.on("error", (error) => {
      if (connected) return client.destroy();
      const body = `${route.label} is not reachable at ${route.host}:${route.port} (${error.code}).\nCheck that it is deployed and running, and that the domain's container port is right.\n`;
      client.end(`HTTP/1.1 502 Bad Gateway\r\nContent-Type: text/plain\r\nContent-Length: ${Buffer.byteLength(body)}\r\nConnection: close\r\n\r\n${body}`);
    });
    client.on("error", () => upstream.destroy());
    client.on("close", () => upstream.destroy());
    upstream.on("close", () => client.destroy());
  });
  server.on("error", (error) => log(`cannot listen on ${port}: ${error.message}`));
  server.listen(port, "0.0.0.0");
  servers.set(port, server);
}

// Isolated compose deployments get their own network instead of dokploy-network.
// Join it so their containers can be reached.
function joinNetwork(name) {
  if (joinedNetworks.has(name)) return;
  const body = JSON.stringify({ Container: os.hostname() });
  const req = http.request(
    {
      socketPath: "/var/run/docker.sock",
      path: `/networks/${encodeURIComponent(name)}/connect`,
      method: "POST",
      headers: { "Content-Type": "application/json", "Content-Length": Buffer.byteLength(body) },
    },
    (res) => {
      res.resume();
      // 200 = joined, 403 = already joined. 404 = not deployed yet; retry later.
      if (res.statusCode === 200 || res.statusCode === 403) {
        joinedNetworks.add(name);
        if (res.statusCode === 200) log(`joined network ${name}`);
      }
    },
  );
  req.on("error", () => {});
  req.end(body);
}

function writeUsed(ports) {
  fs.mkdirSync(STATE_DIR, { recursive: true });
  const tmp = `${STATE_DIR}/used.json.tmp`;
  fs.writeFileSync(tmp, JSON.stringify([...ports].sort((a, b) => a - b)));
  fs.renameSync(tmp, `${STATE_DIR}/used.json`);
}

async function sync() {
  const rows = await sql`
    select d.host, d.port, d."serviceName", d.enabled,
           a."appName" as app_name, a.name as app_label,
           c."appName" as compose_name, c.name as compose_label,
           c."composeType" as compose_type, c."isolatedDeployment" as isolated
    from domain d
    left join application a on a."applicationId" = d."applicationId"
    left join compose c on c."composeId" = d."composeId"
    where d.host ~ '^localhost:[0-9]+$' and d."previewDeploymentId" is null
  `;

  const used = new Set();
  const next = new Map();
  for (const row of rows) {
    const port = Number(row.host.split(":")[1]);
    used.add(port);
    if (!row.enabled || port < START || port > END || next.has(port)) continue;
    const target = row.port || 80;
    if (row.app_name) {
      next.set(port, { host: row.app_name, port: target, label: row.app_label });
    } else if (row.compose_name && row.serviceName) {
      const host =
        row.compose_type === "stack"
          ? `${row.compose_name}_${row.serviceName}`
          : `${row.compose_name}-${row.serviceName}-1`;
      if (row.isolated) joinNetwork(row.compose_name);
      next.set(port, { host, port: target, label: `${row.compose_label} (${row.serviceName})` });
    }
  }
  writeUsed(used);

  for (const [port, route] of next) {
    const old = routes.get(port);
    routes.set(port, route);
    if (!servers.has(port)) listen(port);
    if (!old || old.host !== route.host || old.port !== route.port) {
      log(`http://localhost:${port} -> ${route.host}:${route.port} (${route.label})`);
    }
  }
  for (const port of [...routes.keys()]) {
    if (next.has(port)) continue;
    routes.delete(port);
    servers.get(port)?.close();
    servers.delete(port);
    log(`http://localhost:${port} removed`);
  }
}

async function loop() {
  try {
    await sync();
    if (lastError) log("reconnected to the database");
    lastError = "";
  } catch (error) {
    if (error.message !== lastError) log(`waiting for Dokploy's database: ${error.message}`);
    lastError = error.message;
  }
  setTimeout(loop, INTERVAL_MS);
}

log(`forwarding localhost:${START}-${END} to apps with localhost:<port> domains`);
loop();

for (const signal of ["SIGTERM", "SIGINT"]) {
  process.on(signal, () => process.exit(0));
}
