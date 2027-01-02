// Writes a workerd config for the unchanged Relay sources, through the
// project's own self-hosted generator. The one addition: workerd's implicit
// "internet" service is replaced by a loopback sink, so a request to any other
// host reaches the test instead of the network.
import { readFileSync, writeFileSync } from 'node:fs';
import { pathToFileURL } from 'node:url';

const [repo, settings, output] = process.argv.slice(2);
const { generateConfig } = await import(pathToFileURL(`${repo}/push-relay-worker/self-hosted/configure.mjs`));
const { sinkPort, ...options } = JSON.parse(readFileSync(settings, 'utf8'));
const marker = ' services = [\n';
const config = generateConfig(options);
if (config.split(marker).length !== 2) throw new Error('the generated config changed: review the internet override');
writeFileSync(output, config.replace(marker,
  `${marker}  (name = "internet", external = (address = "127.0.0.1:${sinkPort}", http = ())),\n`), { mode: 0o600 });
