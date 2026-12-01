import { createHash } from 'node:crypto';
import { readdir, readFile, writeFile } from 'node:fs/promises';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const scriptDirectory = path.dirname(fileURLToPath(import.meta.url));
const runtimeDirectory = path.resolve(scriptDirectory, '..');
const repositoryDirectory = path.resolve(runtimeDirectory, '..');
const lockPath = path.join(runtimeDirectory, 'package-lock.json');
const outputPath = path.join(repositoryDirectory, 'NeuralTermApp', 'Resources', 'THIRD_PARTY_NOTICES.txt');
const lock = JSON.parse(await readFile(lockPath, 'utf8'));
const packageEntries = Object.entries(lock.packages ?? {})
  .filter(([packagePath]) => packagePath.startsWith('node_modules/'))
  .sort(([left], [right]) => left.localeCompare(right));

const licenseGroups = new Map();
const packageLines = [];

function licenseName(value) {
  if (typeof value === 'string') return value;
  if (value && typeof value === 'object') return value.type ?? 'Unspecified';
  return 'Unspecified';
}

async function findLicenseFiles(directory) {
  try {
    const entries = await readdir(directory, { withFileTypes: true });
    return entries
      .filter(entry => entry.isFile() && /^(license|licence|copying|notice)(?:[._-].*)?$/i.test(entry.name))
      .map(entry => path.join(directory, entry.name))
      .sort();
  } catch {
    return [];
  }
}

for (const [packagePath, metadata] of packageEntries) {
  const packageName = packagePath.slice('node_modules/'.length);
  const packageDirectory = path.join(runtimeDirectory, packagePath);
  let licenseFiles = await findLicenseFiles(packageDirectory);

  // esbuild's platform-specific optional packages declare MIT but ship no
  // separate license file. Retain the canonical license from the esbuild package.
  if (licenseFiles.length === 0 && licenseName(metadata.license) === 'MIT') {
    licenseFiles = await findLicenseFiles(path.join(runtimeDirectory, 'node_modules', 'esbuild'));
  }
  if (licenseFiles.length === 0) {
    throw new Error(`No license text found for ${packageName}@${metadata.version ?? 'unknown'}`);
  }

  packageLines.push(`- ${packageName}@${metadata.version ?? 'unknown'} — ${licenseName(metadata.license)}`);
  for (const filePath of licenseFiles) {
    const text = (await readFile(filePath, 'utf8')).trim();
    const digest = createHash('sha256').update(text).digest('hex');
    const group = licenseGroups.get(digest) ?? { sources: new Set(), packages: new Set(), text };
    group.sources.add(path.basename(filePath));
    group.packages.add(`${packageName}@${metadata.version ?? 'unknown'}`);
    licenseGroups.set(digest, group);
  }
}

const sections = [
  'TERMORA THIRD-PARTY SOFTWARE NOTICES',
  '',
  'The Agent runtime bundled with Termora includes the packages listed below. This file is generated from AgentRuntime/package-lock.json and the installed package license files.',
  '',
  'PACKAGES',
  ...packageLines,
  '',
  'LICENSE TEXTS',
];

for (const group of licenseGroups.values()) {
  sections.push(
    '',
    `Packages: ${[...group.packages].sort().join(', ')}`,
    `Source files: ${[...group.sources].sort().join(', ')}`,
    '',
    group.text,
  );
}

const noticeText = `${sections.join('\n')}\n`.replace(/[ \t]+(?=\n)/g, '');
await writeFile(outputPath, noticeText, 'utf8');
console.log(`Wrote notices for ${packageEntries.length} packages to ${path.relative(repositoryDirectory, outputPath)}`);
