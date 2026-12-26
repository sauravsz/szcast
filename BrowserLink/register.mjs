// A user-run installer. No browser profile inspection or automatic registration on app launch.
import { constants } from 'node:fs';
import { access, link, mkdir, mkdtemp, readFile, rm, writeFile } from 'node:fs/promises';
import { homedir } from 'node:os';
import { isAbsolute, join, resolve } from 'node:path';
import { pathToFileURL } from 'node:url';
import { parseArgs } from 'node:util';

const name = 'com.sauravsz.szcast.browser';
const folders = new Map([
  ['chrome', 'Google/Chrome'], ['chromium', 'Chromium'], ['brave', 'BraveSoftware/Brave-Browser'],
  ['edge', 'Microsoft Edge'], ['vivaldi', 'Vivaldi'], ['opera', 'com.operasoftware.Opera'],
  ['firefox', 'Mozilla']
]);

export function registration(args) {
  const { values } = parseArgs({ args, options: {
    browser: { type: 'string' }, id: { type: 'string', multiple: true },
    app: { type: 'string', default: '/Applications/szcast.app' },
    directory: { type: 'string' }, apply: { type: 'boolean', default: false }
  } });
  const folder = folders.get(values.browser);
  if (!folder || !isAbsolute(values.app) || !values.app.endsWith('.app')) {
    throw new Error('Specify --browser chrome|chromium|brave|edge|vivaldi|opera|firefox and an absolute .app path.');
  }
  if (values.directory && (!isAbsolute(values.directory) || !values.directory.endsWith('/NativeMessagingHosts'))) {
    throw new Error('Use an absolute --directory ending in /NativeMessagingHosts.');
  }
  const directory = values.directory ?? join(homedir(), 'Library/Application Support', folder, 'NativeMessagingHosts');
  const manifest = { name, description: 'Open a site search in szcast',
    path: join(values.app, 'Contents/Helpers/BrowserLinkHost'), type: 'stdio' };
  if (values.browser === 'firefox') {
    if (values.id) throw new Error('Firefox uses the fixed add-on ID. Omit --id.');
    manifest.allowed_extensions = ['browser-link@szcast.app'];
  } else {
    if (!values.id?.length || !values.id.every(id => /^[a-p]{32}$/.test(id))) {
      throw new Error('Specify --id followed by the exact Chromium extension ID.');
    }
    manifest.allowed_origins = [...new Set(values.id)].map(id => 'chrome-extension://' + id + '/');
  }
  return { directory, file: join(directory, name + '.json'), manifest, apply: values.apply };
}

export async function install({ directory, file, manifest, apply }) {
  const json = JSON.stringify(manifest, null, 2) + '\n';
  if (!apply) return 'Preview only: ' + file + '\n' + json;
  await access(manifest.path, constants.X_OK);
  await mkdir(directory, { recursive: true, mode: 0o700 });
  const scratch = await mkdtemp(join(directory, '.szcast-'));
  try {
    const temp = join(scratch, 'manifest');
    await writeFile(temp, json, { flag: 'wx', mode: 0o600 });
    try {
      await link(temp, file);
    } catch (error) {
      if (error.code !== 'EEXIST') throw error;
      if (await readFile(file, 'utf8') !== json) {
        throw new Error('A different registration exists. Review it manually before replacing: ' + file);
      }
    }
  } finally {
    await rm(scratch, { recursive: true, force: true });
  }
  return 'Registered: ' + file;
}

if (process.argv[1] && import.meta.url === pathToFileURL(resolve(process.argv[1])).href) {
  try { console.log(await install(registration(process.argv.slice(2)))); }
  catch (error) { console.error(error.message); process.exitCode = 1; }
}
