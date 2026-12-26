// Package only the checked-in extension files into a root-level zip for Mozilla unlisted signing.
import { execFile } from 'node:child_process';
import { createHash } from 'node:crypto';
import { copyFile, lstat, mkdir, mkdtemp, readdir, readFile, rename, rm, writeFile } from 'node:fs/promises';
import { dirname, isAbsolute, join, resolve } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { parseArgs, promisify } from 'node:util';

const run = promisify(execFile);
const scriptDir = dirname(fileURLToPath(import.meta.url));
const expectedAddonId = 'browser-link@szcast.app';
const ignoredEntries = new Set(['.DS_Store']);

export const extensionFiles = [
  'automatic.js',
  'fill.js',
  'form.js',
  'inline.js',
  'manifest.json',
  'opt-in.js',
  'popup.html',
  'popup.js',
  'watch.js'
];

export function validateManifest(manifest) {
  if (manifest?.manifest_version !== 3) {
    throw new Error('manifest_version must be 3.');
  }
  if (typeof manifest.version !== 'string' || !/^\d+(?:\.\d+){1,3}$/.test(manifest.version)) {
    throw new Error('manifest.version must be a dotted numeric version (for example 1.2.0).');
  }
  const gecko = manifest.browser_specific_settings?.gecko;
  if (gecko?.id !== expectedAddonId) {
    throw new Error(`browser_specific_settings.gecko.id must be ${expectedAddonId}.`);
  }
  if (typeof gecko.strict_min_version !== 'string' || !/^\d+(?:\.\d+){0,3}$/.test(gecko.strict_min_version)) {
    throw new Error('browser_specific_settings.gecko.strict_min_version must be set.');
  }
  const majorVersion = Number(gecko.strict_min_version.split('.')[0]);
  if (!Array.isArray(gecko.data_collection_permissions?.required)) {
    throw new Error('browser_specific_settings.gecko.data_collection_permissions.required must be an array.');
  }
  if (majorVersion < 142) {
    throw new Error('strict_min_version must be 142.0 or newer when data_collection_permissions is set.');
  }
  if (!Array.isArray(manifest.background?.scripts) || manifest.background.scripts.length === 0) {
    throw new Error('manifest.background.scripts must be a non-empty array for Firefox packaging.');
  }
  const referenced = [
    manifest.background?.service_worker,
    ...manifest.background.scripts,
    manifest.action?.default_popup
  ].filter(Boolean);
  for (const file of referenced) {
    if (!extensionFiles.includes(file)) {
      throw new Error(`Referenced file is not in extensionFiles allowlist: ${file}`);
    }
  }
  return { id: gecko.id, version: manifest.version };
}

export function firefoxManifest(manifest) {
  const { service_worker: _unused, ...background } = manifest.background ?? {};
  void _unused;
  return { ...manifest, background };
}

export function packageOptions(args) {
  const { values } = parseArgs({
    args,
    options: {
      source: { type: 'string', default: join(scriptDir, 'extension') },
      out: { type: 'string', default: resolve(scriptDir, '../build/BrowserLink-extension') }
    }
  });
  if (!isAbsolute(values.source) || !isAbsolute(values.out)) {
    throw new Error('--source and --out must be absolute paths.');
  }
  return { sourceDir: values.source, outDir: values.out };
}

export async function packageExtension({ sourceDir, outDir }) {
  const entries = (await readdir(sourceDir)).filter(entry => !ignoredEntries.has(entry)).sort();
  const expected = [...extensionFiles].sort();
  if (entries.length !== expected.length || entries.some((entry, index) => entry !== expected[index])) {
    throw new Error(`Extension directory must contain exactly: ${expected.join(', ')}. Found: ${entries.join(', ')}`);
  }
  for (const file of expected) {
    const stat = await lstat(join(sourceDir, file));
    if (!stat.isFile()) {
      throw new Error(`Expected regular file (not symlink or directory): ${file}`);
    }
  }

  const manifest = JSON.parse(await readFile(join(sourceDir, 'manifest.json'), 'utf8'));
  const { id, version } = validateManifest(manifest);
  const archiveName = `szcast-browser-link-${version}.zip`;
  const outputPath = join(outDir, archiveName);

  await mkdir(outDir, { recursive: true });
  const scratch = await mkdtemp(join(outDir, '.szcast-zip-'));
  try {
    const stageDir = join(scratch, 'stage');
    await mkdir(stageDir, { recursive: true });
    for (const file of expected) {
      if (file === 'manifest.json') {
        // Keep background.service_worker in the source manifest for Chromium; omit it from the AMO archive.
        await writeFile(join(stageDir, file), JSON.stringify(firefoxManifest(manifest), null, 2) + '\n', 'utf8');
      } else {
        await copyFile(join(sourceDir, file), join(stageDir, file));
      }
    }
    const tempZip = join(scratch, archiveName);
    await run('/usr/bin/zip', ['-X', '-q', tempZip, ...expected], { cwd: stageDir });
    const { stdout } = await run('/usr/bin/unzip', ['-Z1', tempZip]);
    const packaged = stdout.trim().split('\n').filter(Boolean).sort();
    if (packaged.length !== expected.length || packaged.some((entry, index) => entry !== expected[index])) {
      throw new Error(`Unexpected archive contents: ${packaged.join(', ')}`);
    }
    await run('/usr/bin/unzip', ['-tq', tempZip]);
    const sha256 = createHash('sha256').update(await readFile(tempZip)).digest('hex');
    await rename(tempZip, outputPath);
    return { id, version, outputPath, sha256, files: expected };
  } finally {
    await rm(scratch, { recursive: true, force: true });
  }
}

if (process.argv[1] && import.meta.url === pathToFileURL(resolve(process.argv[1])).href) {
  try {
    const result = await packageExtension(packageOptions(process.argv.slice(2)));
    console.log([
      `Created: ${result.outputPath}`,
      `Add-on ID: ${result.id}`,
      `Version: ${result.version}`,
      `SHA-256: ${result.sha256}`,
      `Files: ${result.files.join(', ')}`,
      '',
      'Next: upload this .zip at https://addons.mozilla.org/developers/ as "On your own" (unlisted),',
      'download the signed .xpi, and install it in Zen via about:addons -> gear icon -> Install Add-on From File.'
    ].join('\n'));
  } catch (error) {
    console.error(error.message);
    process.exitCode = 1;
  }
}
