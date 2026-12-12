// Copies the existing static site (../cricket_team_connect, ../cricket_ai_white_green,
// ../shared, ../assets) into ./www preserving relative paths, and writes a
// root redirect to the main app entry. Run via `npm run prepare:web`.
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const appRoot = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const siteRoot = path.resolve(appRoot, '..');
const www = path.join(appRoot, 'www');

fs.rmSync(www, { recursive: true, force: true });
fs.mkdirSync(www, { recursive: true });

for (const dir of ['cricket_team_connect', 'cricket_ai_white_green', 'shared', 'assets']) {
  const from = path.join(siteRoot, dir);
  if (!fs.existsSync(from)) throw new Error(`Missing site directory: ${from}`);
  fs.cpSync(from, path.join(www, dir), { recursive: true });
}

fs.writeFileSync(
  path.join(www, 'index.html'),
  `<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><meta http-equiv="refresh" content="0; url=cricket_team_connect/code.html"><title>BATZILO</title></head><body><script>location.replace('cricket_team_connect/code.html');</script></body></html>\n`
);

console.log(`Prepared ${www} from ${siteRoot}`);
