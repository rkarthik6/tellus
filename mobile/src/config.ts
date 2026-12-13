import {Platform} from 'react-native';

// Backend origin (no /api/v1 suffix). Shared by the API client and pages opened in the browser.
const configuredOrigin = process.env.EXPO_PUBLIC_API_URL;
if (!__DEV__ && (!configuredOrigin || !/^https:\/\/[^/?#@]+\/?$/.test(configuredOrigin))) {
  throw new Error('A release build requires an HTTPS API origin');
}
export const apiBase = configuredOrigin?.replace(/\/$/, '') ||
  (Platform.OS === 'android' ? 'http://10.0.2.2:8000' : 'http://localhost:8000');
