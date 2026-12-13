// Extends app.json. Cleartext HTTP is needed only to reach the local dev API
// (http://10.0.2.2:8000); production builds must use HTTPS.
// A build counts as production when APP_VARIANT=production or EAS_BUILD_PROFILE=production.
// Takes effect at prebuild: rerun `npx expo prebuild --clean` (or an EAS build) after changing it.
const production = process.env.APP_VARIANT === 'production' || process.env.EAS_BUILD_PROFILE === 'production';

module.exports = ({config}) => ({
  ...config,
  plugins: (config.plugins || []).map(plugin => {
    if (!Array.isArray(plugin) || plugin[0] !== 'expo-build-properties') return plugin;
    const [name, options = {}] = plugin;
    return [name, {...options, android: {...options.android, usesCleartextTraffic: !production}}];
  }),
});
