import type {
  AdminPlatformApi,
  CancellationPolicy,
  FeatureFlag,
  FirebaseStatus,
  JobsOverview,
  MaintenanceState,
  MasterEntry,
  MasterList,
  NotificationTemplate,
  PaymentGatewayStatus,
  Setting,
  Branding,
  SystemHealth,
} from '../types/platform';
import type { Query } from './http';

type Call = <T>(method: string, path: string, opts?: { token?: string; body?: unknown; query?: Query }) => Promise<T>;

const enc = encodeURIComponent;

/** HTTP adapter for master data and settings (backend/app/admin_platform_api.py). */
export function createLivePlatform(call: Call): AdminPlatformApi {
  return {
    masters: (token, kind, q) => call<MasterList>('GET', `/masters/${kind}`, { token, query: { q: q?.trim() } }),
    saveMaster: (token, kind, id, input) =>
      id ? call<MasterEntry>('PUT', `/masters/${kind}/${enc(id)}`, { token, body: input }) : call<MasterEntry>('POST', `/masters/${kind}`, { token, body: input }),
    cancellationPolicies: (token) => call<CancellationPolicy[]>('GET', '/masters/cancellation-policies', { token }),
    settings: (token) => call<{ canManage: boolean; items: Setting[] }>('GET', '/settings', { token }),
    saveSetting: (token, key, value, version) => call<Setting>('PUT', `/settings/values/${enc(key)}`, { token, body: { value, version } }),
    branding: (token) => call<Branding>('GET', '/settings/branding', { token }),
    saveBranding: (token, appName, version) => call<Branding>('PUT', '/settings/branding', { token, body: { app_name: appName, version } }),
    featureFlags: (token) => call<{ canManage: boolean; items: FeatureFlag[] }>('GET', '/settings/feature-flags', { token }),
    saveFeatureFlag: (token, code, enabled, description) =>
      call<FeatureFlag>('PUT', `/settings/feature-flags/${enc(code)}`, { token, body: { enabled, description } }),
    templates: (token) => call<NotificationTemplate[]>('GET', '/settings/notification-templates', { token }),
    createTemplate: (token, code, channel, subject, body) =>
      call<NotificationTemplate>('POST', '/settings/notification-templates', { token, body: { code, channel, subject, body } }),
    addTemplateVersion: (token, id, subject, body) =>
      call<NotificationTemplate>('POST', `/settings/notification-templates/${enc(id)}/versions`, { token, body: { subject, body } }),
    paymentGateway: (token) => call<PaymentGatewayStatus>('GET', '/settings/payment-gateway', { token }),
    firebase: (token) => call<FirebaseStatus>('GET', '/settings/firebase', { token }),
    health: (token) => call<SystemHealth>('GET', '/settings/health', { token }),
    jobs: (token) => call<JobsOverview>('GET', '/settings/jobs', { token }),
    maintenance: (token) => call<MaintenanceState>('GET', '/settings/maintenance', { token }),
    setMaintenance: (token, enabled, message) => call<MaintenanceState>('PUT', '/settings/maintenance', { token, body: { enabled, message } }),
  };
}
