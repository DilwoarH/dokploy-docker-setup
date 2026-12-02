// Runs inside the dokploy container before Dokploy starts (see docker-compose.yml).
//
// Dokploy hard-codes generated domains as <app>-<hash>-<server-ip>.sslip.io,
// with no setting to change it. For local use this rewrites the built code so
// generated domains become <app>-<hash>.<LOCAL_DOMAIN_SUFFIX> (default: localhost).
// Browsers, curl and macOS resolve *.localhost to this machine, and Traefik routes
// it to the app. It affects the "Generate domain" button, templates and the
// onboarding demo app. Existing domains are not changed.
//
// It never stops Dokploy from starting: if the code it looks for is missing
// (for example after a Dokploy update), it prints a warning and generated
// domains fall back to sslip.io.
import fs from "node:fs";
import path from "node:path";

const enabled = (process.env.LOCAL_DOMAINS ?? "true").toLowerCase() === "true";
const suffix = (process.env.LOCAL_DOMAIN_SUFFIX || "localhost").toLowerCase();
const roots = ["/app/dist", "/app/.next/server"];
const log = (msg) => console.log(`[local-domains] ${msg}`);

// Matches the end of the compiled template literal in generateRandomDomain:
//   return `${name}-${hash}-${ipSlug}.sslip.io`
const original = /-\$\{[A-Za-z_$][\w$]*\}\.sslip\.io`/g;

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
  if (!enabled) {
    log("disabled (LOCAL_DOMAINS is not true); generated domains use sslip.io");
    process.exit(0);
  }
  if (!/^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)*$/.test(suffix)) {
    log(`invalid LOCAL_DOMAIN_SUFFIX "${suffix}"; leaving Dokploy unchanged`);
    process.exit(0);
  }

  // The patch edits files inside the container, so it only applies once per
  // container. A marker records which suffix was used.
  const marker = "/app/.local-domains-patched";
  const previous = fs.existsSync(marker) ? fs.readFileSync(marker, "utf8").trim() : "";
  if (previous) {
    if (previous === suffix) {
      log(`generated domains already use *.${suffix}`);
    } else {
      log(`WARNING: this container was already patched for *.${previous}.`);
      log("To switch suffix, recreate it: docker compose up -d --force-recreate dokploy");
    }
    process.exit(0);
  }

  const replacement = `.${suffix}\``;
  let changedFiles = 0;

  for (const root of roots) {
    for (const file of jsFiles(root)) {
      const source = fs.readFileSync(file, "utf8");
      original.lastIndex = 0;
      if (original.test(source)) {
        original.lastIndex = 0;
        fs.writeFileSync(file, source.replace(original, replacement));
        changedFiles++;
      }
    }
  }

  if (changedFiles > 0) {
    fs.writeFileSync(marker, `${suffix}\n`);
    log(`generated domains will use *.${suffix} (patched ${changedFiles} files)`);
  } else {
    log("WARNING: could not find Dokploy's domain generator; this Dokploy version may have changed.");
    log("Generated domains will use sslip.io. You can still type <name>.localhost domains by hand.");
  }
} catch (error) {
  log(`WARNING: patch failed (${error.message}); generated domains will use sslip.io`);
}
