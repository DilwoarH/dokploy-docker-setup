// Runs inside the dokploy container before Dokploy starts (see docker-compose.yml).
//
// Dokploy hard-codes generated domains as <app>-<hash>-<server-ip>.sslip.io,
// with no setting to change it. This rewrites the built code so that a
// generated domain is localhost:<port> instead, using the lowest free port in
// APP_PORT_START..APP_PORT_END. The dokploy-ports service (port-proxy.mjs)
// listens on that port and forwards it to the app.
//
// It affects the "Generate domain" button, templates (including ${domain}
// variables) and the onboarding demo app. Existing domains are not changed.
// It also lets Dokploy's domain form accept localhost:<port>, which its
// hostname check would otherwise reject because of the colon.
//
// Ports are picked using two files in /etc/dokploy/local-ports:
//   used.json      ports already saved on a domain (written by dokploy-ports)
//   reserved.json  ports handed out recently but maybe not saved yet (kept 1 hour)
//
// It never stops Dokploy from starting: if the code it looks for is missing
// (for example after a Dokploy update), it prints a warning and generated
// domains fall back to sslip.io.
import fs from "node:fs";
import path from "node:path";

const roots = ["/app/dist", "/app/.next/server", "/app/.next/static"];
const log = (msg) => console.log(`[local-ports] ${msg}`);

// The compiled template literal in generateRandomDomain:
//   return `${name}-${hash}-${ipSlug}.sslip.io`
const original = /`\$\{[^`]*\}-\$\{[A-Za-z_$][\w$]*\}-\$\{[A-Za-z_$][\w$]*\}\.sslip\.io`/g;

// Dokploy's hostname check, used by the domain form (browser and server).
// It gets a second alternative that allows localhost:<port>.
const hostnameRegex =
  "/^(?:[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?\\.)*[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?$/";
const hostnameOrPort =
  "/^(?:(?:[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?\\.)*[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?|localhost:\\d{1,5})$/";

// Replaces the template literal. It is an expression that picks a port and
// falls back to the original sslip.io domain if anything goes wrong.
const allocator = (fallback) =>
  `((f)=>{try{` +
  `const fs=process.getBuiltinModule("node:fs"),d="/etc/dokploy/local-ports";` +
  `const a=Number(process.env.APP_PORT_START||8000),b=Number(process.env.APP_PORT_END||8099);` +
  `const rd=(n)=>{try{return JSON.parse(fs.readFileSync(d+"/"+n,"utf8"))}catch{return null}};` +
  `const used=new Set((rd("used.json")||[]).map(Number)),now=Date.now();` +
  `const res=Object.fromEntries(Object.entries(rd("reserved.json")||{}).filter(([,t])=>now-t<36e5));` +
  `for(let p=a;p<=b;p++){if(!used.has(p)&&!res[p]){res[p]=now;fs.mkdirSync(d,{recursive:true});` +
  `fs.writeFileSync(d+"/reserved.json",JSON.stringify(res));return"localhost:"+p}}` +
  `console.warn("[local-ports] no free port between "+a+" and "+b+"; using sslip.io")` +
  `}catch(e){console.warn("[local-ports] "+e.message)}return f()})(()=>${fallback})`;

function* jsFiles(dir) {
  let entries;
  try {
    entries = fs.readdirSync(dir, { withFileTypes: true });
  } catch {
    return;
  }
  for (const entry of entries) {
    const full = path.join(dir, entry.name);
    if (entry.isDirectory()) yield* jsFiles(full);
    else if (/\.(m?js|cjs)$/.test(entry.name)) yield full;
  }
}

try {
  const range = `${process.env.APP_PORT_START || 8000}-${process.env.APP_PORT_END || 8099}`;

  // The patch edits files inside the container, so it only applies once per container.
  const marker = "/app/.local-ports-patched";
  if (fs.existsSync(marker)) {
    log(`generated domains already use localhost:<port> (ports ${range})`);
    process.exit(0);
  }

  let generatorFiles = 0;
  let validatorFiles = 0;
  for (const root of roots) {
    for (const file of jsFiles(root)) {
      let source = fs.readFileSync(file, "utf8");
      let changed = false;
      original.lastIndex = 0;
      if (original.test(source)) {
        original.lastIndex = 0;
        source = source.replace(original, (match) => allocator(match));
        generatorFiles++;
        changed = true;
      }
      if (source.includes(hostnameRegex)) {
        source = source.split(hostnameRegex).join(hostnameOrPort);
        validatorFiles++;
        changed = true;
      }
      if (changed) fs.writeFileSync(file, source);
    }
  }

  if (generatorFiles > 0 && validatorFiles > 0) {
    fs.writeFileSync(marker, `${range}\n`);
    log(`generated domains will use localhost:<port> (ports ${range})`);
  } else {
    log("WARNING: could not find the code to patch; this Dokploy version may have changed.");
    log(`(domain generator found in ${generatorFiles} files, hostname check in ${validatorFiles} files)`);
    log("Generated domains may use sslip.io, and localhost:<port> may be rejected as a domain.");
  }
} catch (error) {
  log(`WARNING: patch failed (${error.message}); generated domains will use sslip.io`);
}
