// Runs inside the dokploy container before Dokploy starts (see docker-compose.yml).
//
// On a fresh install Dokploy writes /etc/dokploy/traefik/dynamic/dokploy.yml
// with an empty `routers: {}`. Traefik rejects that file ("routers cannot be a
// standalone element") and then ignores EVERY file in the dynamic folder, so
// no domain routes at all.
//
// This makes sure dokploy.yml always has at least one router: a placeholder
// that matches no real host and goes to Traefik's built-in noop service.
// Dokploy leaves an existing dokploy.yml in place and only adds or removes its
// own routers, so the placeholder stays. It never stops Dokploy from starting.
import fs from "node:fs";
import path from "node:path";
import { createRequire } from "node:module";

const file = "/etc/dokploy/traefik/dynamic/dokploy.yml";
const routerName = "local-placeholder-router";
const router = {
  rule: "Host(`placeholder.invalid`)",
  service: "noop@internal",
  entryPoints: ["web"],
};
const log = (msg) => console.log(`[traefik-config] ${msg}`);

try {
  // The Dokploy image ships the `yaml` package; load it from there.
  const YAML = createRequire("/app/package.json")("yaml");

  let config;
  if (fs.existsSync(file)) {
    config = YAML.parse(fs.readFileSync(file, "utf8")) || {};
  } else {
    // Same service Dokploy would write, so its own code finds what it expects.
    config = {
      http: {
        services: {
          "dokploy-service-app": {
            loadBalancer: { servers: [{ url: `http://dokploy:${process.env.PORT || 3000}` }], passHostHeader: true },
          },
        },
      },
    };
  }

  config.http ??= {};
  const routers = (config.http.routers ??= {});
  if (Object.keys(routers).length > 0) {
    log("dokploy.yml already has routers");
  } else {
    routers[routerName] = router;
    fs.mkdirSync(path.dirname(file), { recursive: true });
    fs.writeFileSync(file, YAML.stringify(config), "utf8");
    log("added a placeholder router to dokploy.yml so Traefik loads all routes");
  }
} catch (error) {
  log(`WARNING: could not check ${file} (${error.message})`);
}
