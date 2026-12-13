// Native build preflight: `npm run preflight -- android|ios`. Exit code 1 if anything is BLOCKED.
// Based on the Native Acceptance Checkpoint 1 package, extended with the blockers actually hit on Windows.
const fs = require('node:fs');
const path = require('node:path');
const {spawnSync} = require('node:child_process');

const platform = process.argv[2] || 'android';
if (!['android', 'ios'].includes(platform)) { console.error('Use android or ios'); process.exit(2); }
const config = require('../app.json').expo;
const pkg = require('../package.json');
const lock = require('../package-lock.json').packages[''];
let failures = 0;

function check(ok, label, hint = '') {
  console.log(`${ok ? 'PASS   ' : 'BLOCKED'} ${label}${!ok && hint ? `\n        -> ${hint}` : ''}`);
  if (!ok) failures++;
}
function warn(label) { console.log(`WARN    ${label}`); }

for (const section of ['dependencies', 'devDependencies']) {
  check(JSON.stringify(Object.entries(pkg[section]).sort()) === JSON.stringify(Object.entries(lock[section]).sort()),
    `${section} match package-lock.json`, 'run npm.cmd install and commit package-lock.json');
}
check(fs.existsSync('node_modules/expo/package.json'), 'Expo installed', 'run npm.cmd ci');
check(fs.existsSync('node_modules/typescript/package.json'), 'Local TypeScript installed', 'run npm.cmd ci');
const nodeMajor = Number(process.versions.node.split('.')[0]);
if (![20, 22].includes(nodeMajor)) warn(`Node ${process.versions.node}: Expo SDK 54 is tested on Node 20/22 LTS`);

const file = config[platform].googleServicesFile;
check(!!file && fs.existsSync(file), `Firebase configuration present (${file})`,
  'download it from the Firebase console; without it only the developer login works');

if (platform === 'android') {
  if (file && fs.existsSync(file)) {
    try {
      const data = JSON.parse(fs.readFileSync(file, 'utf8'));
      check(data.client.some(c => c.client_info?.android_client_info?.package_name === config.android.package),
        `Firebase Android package is ${config.android.package}`);
    } catch { check(false, 'google-services.json is valid JSON'); }
  }

  // Gradle uses JAVA_HOME, not the java on PATH. Android Studio's bundled JBR can be JDK 25, which breaks RN 0.81.
  const javaHome = process.env.JAVA_HOME;
  const javaBin = javaHome ? path.join(javaHome, 'bin', process.platform === 'win32' ? 'java.exe' : 'java') : 'java';
  const java = spawnSync(javaBin, ['-version'], {encoding: 'utf8'});
  const version = (/version "([^"]+)"/.exec(java.stderr || '') || [])[1] || 'unknown';
  check(/^17[.]/.test(version), `JDK used by Gradle is 17 (JAVA_HOME=${javaHome || 'unset'} -> ${version})`,
    'set JAVA_HOME to a JDK 17, e.g. C:\\Program Files\\Eclipse Adoptium\\jdk-17...');

  let sdkDir = process.env.ANDROID_HOME || process.env.ANDROID_SDK_ROOT;
  try {
    const m = /^sdk\.dir=(.*)$/m.exec(fs.readFileSync('android/local.properties', 'utf8'));
    if (m) sdkDir = m[1].replace(/\\:/g, ':').replace(/\\\\/g, '\\').trim();
  } catch { /* no local.properties: fall back to ANDROID_HOME */ }
  check(!!sdkDir, 'Android SDK configured (android/local.properties or ANDROID_HOME)');
  // A space in the SDK path makes CMake use 8.3 short names; clang then links without libc++.
  check(!!sdkDir && !/\s/.test(sdkDir), `Android SDK path has no spaces (${sdkDir || 'unset'})`,
    'cmd /c mklink /J C:\\Android\\Sdk "%LOCALAPPDATA%\\Android\\Sdk" then sdk.dir=C\\:\\\\Android\\\\Sdk in android/local.properties');

  if (fs.existsSync('android/app/build.gradle')) {
    const gradle = fs.readFileSync('android/app/build.gradle', 'utf8');
    const matchesPackage = key => gradle.split(/\r?\n/).some(line => {
      const declaration = line.trim().split(/\s+/);
      return declaration[0] === key && [
        JSON.stringify(config.android.package), "'" + config.android.package + "'",
      ].includes(declaration[1]);
    });
    check(matchesPackage('namespace') && matchesPackage('applicationId'),
      `android/app/build.gradle namespace and applicationId are ${config.android.package}`,
      'regenerate: npx.cmd expo prebuild --platform android --clean');
  }
} else {
  check(process.platform === 'darwin', 'macOS required');
  const x = spawnSync('xcodebuild', ['-version']);
  check(x.status === 0, 'Xcode available');
  if (file && fs.existsSync(file)) {
    check(new RegExp('<key>\\s*BUNDLE_ID\\s*</key>\\s*<string>\\s*' + config.ios.bundleIdentifier.replace(/\./g, '\\.') + '\\s*</string>')
      .test(fs.readFileSync(file, 'utf8')), 'Firebase iOS bundle matches (XML plist)');
  }
}

console.log(failures ? `\n${failures} blocker(s)` : '\nNo blockers');
process.exitCode = failures ? 1 : 0;
