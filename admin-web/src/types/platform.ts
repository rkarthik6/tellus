/** Master data (ADM-066–074) and system settings (ADM-109–116): backend/database/admin_platform.sql (0030). */

export type MasterKind = 'countries' | 'states' | 'cities' | 'localities' | 'ball_types' | 'match_formats' | 'facility_types' | 'tax_categories';

export interface MasterEntry {
  id: string;
  name: string;
  code?: string;
  parent?: { id: string; name: string };
  children?: number;
  overs?: number | null;
  rateBps?: number;
}

export interface MasterList {
  kind: MasterKind;
  canManage: boolean;
  items: MasterEntry[];
}

export interface MasterInput {
  name: string;
  code?: string;
  parentId?: string;
  overs?: number | null;
  rateBps?: number;
}

export interface CancellationPolicy {
  rules: { noticeMinutes: number; refundBps: number }[];
  holdSeconds: number;
  grounds: number;
}

/** The app name shown by the admin web and the mobile app (0048). version 0: never saved (default "pitchGo"). */
export interface Branding {
  appName: string;
  version: number;
  updatedAt: string | null;
  updatedBy: string | null;
  canManage: boolean;
}

export interface Setting {
  key: string;
  value: unknown;
  version: number;
  updatedAt: string | null;
  updatedBy?: string | null;
}

export interface FeatureFlag {
  id: string;
  code: string;
  enabled: boolean;
  description: string | null;
  updatedAt: string | null;
  updatedBy?: string | null;
}

export type TemplateChannel = 'EMAIL' | 'SMS' | 'PUSH';

export interface NotificationTemplate {
  id: string;
  code: string;
  channel: TemplateChannel;
  versions: { version: number; subject: string | null; body: string }[];
}

export interface WebhookCounts {
  byStatus: Record<string, number>;
  lastReceivedAt: string | null;
}

export interface PaymentGatewayStatus {
  provider: string;
  mode: 'test' | 'live' | null;
  keyIdPrefix: string | null;
  keySecretConfigured: boolean;
  webhookSecretConfigured: boolean;
  liveEnabled: boolean;
  usable: boolean;
  webhooks: WebhookCounts;
}

export interface FirebaseStatus {
  projectConfigured: boolean;
  projectId: string | null;
  credentialsConfigured: boolean;
  credentialsFilePresent: boolean;
  localDevSignIn: boolean;
  mockIdentity: boolean;
  identityStore: string;
}

export interface SystemHealth {
  api: { version: string; environment: string; uptimeSeconds: number };
  database: { reachable: boolean; roundTripMs: number; migration: string; postgres: string; time: string };
  redis: { configured: boolean; reachable: boolean | null };
  stores: Record<string, string | null>;
}

export interface JobsOverview {
  jobs: { type: string; status: string; count: number }[];
  recentJobs: { id: string; type: string; status: string; scheduledAt: string; attempts: number }[];
  outbox: { published: number; pending: number; oldestPendingAt: string | null; byType: { type: string; pending: number; published: number }[] };
  webhooks: WebhookCounts;
}

export interface MaintenanceState {
  enabled: boolean;
  message: string | null;
  canManage: boolean;
  updatedAt: string | null;
  updatedBy: string | null;
}

export interface AdminPlatformApi {
  masters(token: string, kind: MasterKind, q?: string | null): Promise<MasterList>;
  saveMaster(token: string, kind: MasterKind, id: string | null, input: MasterInput): Promise<MasterEntry>;
  cancellationPolicies(token: string): Promise<CancellationPolicy[]>;
  settings(token: string): Promise<{ canManage: boolean; items: Setting[] }>;
  saveSetting(token: string, key: string, value: unknown, version: number | null): Promise<Setting>;
  branding(token: string): Promise<Branding>;
  saveBranding(token: string, appName: string, version: number): Promise<Branding>;
  featureFlags(token: string): Promise<{ canManage: boolean; items: FeatureFlag[] }>;
  saveFeatureFlag(token: string, code: string, enabled: boolean, description: string | null): Promise<FeatureFlag>;
  templates(token: string): Promise<NotificationTemplate[]>;
  createTemplate(token: string, code: string, channel: TemplateChannel, subject: string | null, body: string): Promise<NotificationTemplate>;
  addTemplateVersion(token: string, id: string, subject: string | null, body: string): Promise<NotificationTemplate>;
  paymentGateway(token: string): Promise<PaymentGatewayStatus>;
  firebase(token: string): Promise<FirebaseStatus>;
  health(token: string): Promise<SystemHealth>;
  jobs(token: string): Promise<JobsOverview>;
  maintenance(token: string): Promise<MaintenanceState>;
  setMaintenance(token: string, enabled: boolean, message: string | null): Promise<MaintenanceState>;
}
