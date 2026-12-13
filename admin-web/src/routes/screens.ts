import type { Permission } from '../permissions/roles';

/**
 * The 116-screen inventory from docs/admin-web-plan.md.
 *
 * Every admin screen is registered here once. The router, the sidebar and the
 * permission guard all read from this list, so a screen's permission is
 * defined in exactly one place.
 */

export type ModuleKey =
  | 'auth'
  | 'dashboard'
  | 'users'
  | 'owners'
  | 'grounds'
  | 'bookings'
  | 'finance'
  | 'masters'
  | 'marketing'
  | 'support'
  | 'reports'
  | 'security'
  | 'settings';

export type Access =
  /** Reachable without a session (sign-in flow). */
  | { kind: 'public' }
  /** Any signed-in admin (their own account). */
  | { kind: 'authenticated' }
  /** Signed-in admin holding this permission. */
  | { kind: 'permission'; permission: Permission };

export interface Screen {
  id: string;
  title: string;
  module: ModuleKey;
  phase: number;
  path: string;
  access: Access;
  /** Shown in the sidebar. Detail and action screens are reached from a list instead. */
  nav: boolean;
  /** Implemented. Everything else renders the "planned" placeholder. */
  built: boolean;
}

export const MODULES: Record<ModuleKey, { label: string; phase: number }> = {
  auth: { label: 'Account', phase: 1 },
  dashboard: { label: 'Dashboard', phase: 2 },
  users: { label: 'Customers', phase: 3 },
  owners: { label: 'Ground owners', phase: 4 },
  grounds: { label: 'Grounds', phase: 5 },
  bookings: { label: 'Bookings', phase: 6 },
  finance: { label: 'Finance', phase: 7 },
  masters: { label: 'Master data', phase: 8 },
  marketing: { label: 'Marketing', phase: 9 },
  support: { label: 'Support', phase: 10 },
  reports: { label: 'Reports', phase: 11 },
  security: { label: 'Security', phase: 12 },
  settings: { label: 'System', phase: 13 },
};

type Row = [id: number, title: string, path: string, permission: Permission | null, nav?: boolean, built?: boolean];

function group(module: ModuleKey, rows: Row[]): Screen[] {
  const phase = MODULES[module].phase;
  return rows.map(([n, title, path, permission, nav = true, built = false]) => ({
    id: `ADM-${String(n).padStart(3, '0')}`,
    title,
    module,
    phase,
    path,
    access: permission ? { kind: 'permission', permission } : { kind: 'authenticated' },
    nav,
    built,
  }));
}

const PUBLIC: Access = { kind: 'public' };

export const SCREENS: Screen[] = [
  // Phase 1 — foundation and authentication
  { id: 'ADM-001', title: 'Admin login', module: 'auth', phase: 1, path: '/login', access: PUBLIC, nav: false, built: true },
  { id: 'ADM-002', title: 'MFA verification', module: 'auth', phase: 1, path: '/login/mfa', access: PUBLIC, nav: false, built: true },
  { id: 'ADM-003', title: 'Forgot password', module: 'auth', phase: 1, path: '/forgot-password', access: PUBLIC, nav: false, built: true },
  { id: 'ADM-004', title: 'Reset password', module: 'auth', phase: 1, path: '/reset-password', access: PUBLIC, nav: false, built: true },
  ...group('auth', [
    [5, 'Admin profile', '/account/profile', null, true, true],
    [6, 'Change password', '/account/password', null, true, true],
    [7, 'Active sessions', '/account/sessions', null, true, true],
    [8, 'Unauthorized access', '/unauthorized', null, false, true],
  ]),

  ...group('dashboard', [
    [9, 'Main dashboard', '/dashboard', 'dashboard:view', true, true],
    [10, 'Booking analytics', '/dashboard/bookings', 'dashboard:view', true, true],
    [11, 'Revenue analytics', '/dashboard/revenue', 'finance:view', true, true],
    [12, 'Pending actions', '/dashboard/pending', 'dashboard:view', true, true],
  ]),

  ...group('users', [
    [13, 'Customer listing', '/users', 'users:view', true, true],
    [14, 'Customer details', '/users/:customerId', 'users:view', false, true],
    [15, 'Customer booking history', '/users/:customerId/bookings', 'users:view', false, true],
    [16, 'Customer transaction history', '/users/:customerId/transactions', 'finance:view', false, true],
    [17, 'Blocked and suspended users', '/users/suspended', 'users:view', true, true],
    [18, 'Account deletion requests', '/users/deletion-requests', 'users:manage', true, true],
    [19, 'Customer activity logs', '/users/activity', 'audit:view', true, true],
  ]),

  ...group('owners', [
    [20, 'Ground owner listing', '/owners', 'owners:view', true, true],
    [21, 'New owner applications', '/owners/applications', 'owners:view', true, true],
    [22, 'Owner application details', '/owners/applications/:applicationId', 'owners:view', false, true],
    [23, 'KYC document verification', '/owners/applications/:applicationId/kyc', 'owners:verify', false, true],
    [24, 'Approve or reject application', '/owners/applications/:applicationId/decision', 'owners:verify', false, true],
    [25, 'Owner profile', '/owners/:ownerId', 'owners:view', false, true],
    [26, 'Owner organization details', '/owners/:ownerId/organization', 'owners:view', false, true],
    [27, 'Owner bank account verification', '/owners/bank-verification', 'owners:verify', true, true],
    [28, 'Suspended ground owners', '/owners/suspended', 'owners:view', true, true],
  ]),

  ...group('grounds', [
    [29, 'All grounds', '/grounds', 'grounds:view', true, true],
    [30, 'Pending ground approvals', '/grounds/pending', 'grounds:view', true, true],
    [31, 'Ground details', '/grounds/:groundId', 'grounds:view', false, true],
    [32, 'Ground verification', '/grounds/:groundId/verification', 'grounds:verify', false, true],
    [33, 'Ground image moderation', '/grounds/image-moderation', 'grounds:verify', true, true],
    [34, 'Playing area management', '/grounds/:groundId/areas', 'grounds:manage', false, true],
    [35, 'Facilities management', '/grounds/:groundId/facilities', 'grounds:manage', false, true],
    [36, 'Pricing and rate review', '/grounds/pricing-review', 'grounds:verify', true, true],
    [37, 'Ground operating hours', '/grounds/:groundId/hours', 'grounds:manage', false, true],
    [38, 'Maintenance and closures', '/grounds/closures', 'grounds:manage', true, true],
    [39, 'Ground availability calendar', '/grounds/availability', 'grounds:view', true, true],
    [40, 'Suspended and inactive grounds', '/grounds/inactive', 'grounds:view', true, true],
  ]),

  ...group('bookings', [
    [41, 'All bookings', '/bookings', 'bookings:view', true, true],
    [42, 'Booking details', '/bookings/:bookingId', 'bookings:view', false, true],
    [43, 'Upcoming bookings', '/bookings/upcoming', 'bookings:view', true, true],
    [44, 'Completed bookings', '/bookings/completed', 'bookings:view', true, true],
    [45, 'Cancelled bookings', '/bookings/cancelled', 'bookings:view', true, true],
    [46, 'Expired booking holds', '/bookings/expired-holds', 'bookings:view', true, true],
    [47, 'Reschedule requests', '/bookings/reschedules', 'bookings:view', true, true],
    [48, 'Manual booking management', '/bookings/manual', 'bookings:view', true, true],
    [49, 'Booking conflict monitoring', '/bookings/conflicts', 'bookings:view', true, true],
    [50, 'Match session and team details', '/bookings/:bookingId/session', 'bookings:view', false, true],
  ]),

  ...group('finance', [
    // Phase 7 (migration 0036) is read-only: the server needs finance:view for every gateway. The approval
    // queues keep finance:approve in the web app, since only approvers act on them once decisions open.
    [51, 'Financial dashboard', '/finance', 'finance:view', true, true],
    [52, 'Payment transactions', '/finance/payments', 'finance:view', true, true],
    [53, 'Payment details', '/finance/payments/:paymentId', 'finance:view', false, true],
    [54, 'Failed payments', '/finance/payments/failed', 'finance:view', true, true],
    [55, 'Refund requests', '/finance/refunds', 'finance:view', true, true],
    [56, 'Refund details', '/finance/refunds/:refundId', 'finance:view', false, true],
    [57, 'Refund approval', '/finance/refunds/approvals', 'finance:approve', true, true],
    [58, 'Commission configuration', '/finance/commission', 'finance:view', true, true],
    [59, 'Commission earnings', '/finance/commission/earnings', 'finance:view', true, true],
    [60, 'Owner settlements', '/finance/settlements', 'finance:view', true, true],
    [61, 'Settlement details', '/finance/settlements/:settlementId', 'finance:view', false, true],
    [62, 'Settlement approval', '/finance/settlements/approvals', 'finance:approve', true, true],
    [63, 'Payment reconciliation', '/finance/reconciliation', 'finance:view', true, true],
    [64, 'Invoice and GST records', '/finance/invoices', 'finance:view', true, true],
    [65, 'Financial ledger', '/finance/ledger', 'finance:view', true, true],
  ]),

  ...group('masters', [
    [66, 'Countries', '/masters/countries', 'masters:view', true, true],
    [67, 'States', '/masters/states', 'masters:view', true, true],
    [68, 'Cities', '/masters/cities', 'masters:view', true, true],
    [69, 'Areas and localities', '/masters/areas', 'masters:view', true, true],
    [70, 'Cricket ball types', '/masters/ball-types', 'masters:view', true, true],
    [71, 'Match formats', '/masters/formats', 'masters:view', true, true],
    [72, 'Facility types', '/masters/facilities', 'masters:view', true, true],
    [73, 'Cancellation policies', '/masters/cancellation-policies', 'masters:view', true, true],
    [74, 'Tax configuration', '/masters/tax', 'finance:configure', true, true],
  ]),

  ...group('marketing', [
    [75, 'Home page banners', '/marketing/banners', 'marketing:view', true, true],
    [76, 'Featured grounds', '/marketing/featured', 'marketing:view', true, true],
    [77, 'Coupons', '/marketing/coupons', 'marketing:view', true, true],
    [78, 'Promotional offers', '/marketing/offers', 'marketing:view', true, true],
    [79, 'Campaigns', '/marketing/campaigns', 'marketing:view', true, true],
    [80, 'Push notifications', '/marketing/push', 'marketing:view', true, true],
    [81, 'FAQs', '/marketing/faqs', 'marketing:view', true, true],
    [82, 'Terms and privacy policy', '/marketing/legal', 'marketing:view', true, true],
  ]),

  ...group('support', [
    [83, 'Support dashboard', '/support', 'support:view', true, true],
    [84, 'Support tickets', '/support/tickets', 'support:view', true, true],
    [85, 'Ticket details', '/support/tickets/:ticketId', 'support:view', false, true],
    [86, 'Booking disputes', '/support/booking-disputes', 'support:view', true, true],
    [87, 'Payment disputes', '/support/payment-disputes', 'support:view', true, true],
    [88, 'Ground complaints', '/support/ground-complaints', 'support:view', true, true],
    [89, 'Reviews and ratings moderation', '/support/reviews', 'support:view', true, true],
  ]),

  ...group('reports', [
    [90, 'Booking reports', '/reports/bookings', 'reports:view', true, true],
    [91, 'Revenue reports', '/reports/revenue', 'finance:view', true, true],
    [92, 'Ground performance', '/reports/grounds', 'reports:view', true, true],
    [93, 'Owner performance', '/reports/owners', 'reports:view', true, true],
    [94, 'Customer acquisition', '/reports/acquisition', 'reports:view', true, true],
    [95, 'Ground occupancy', '/reports/occupancy', 'reports:view', true, true],
    [96, 'Cancellations and refunds', '/reports/cancellations', 'reports:view', true, true],
    [97, 'City-wise performance', '/reports/cities', 'reports:view', true, true],
    [98, 'Report export history', '/reports/exports', 'reports:view', true, true],
  ]),

  ...group('security', [
    // Reads need security:view; actions inside check security:manage / admins:manage (admin_security.sql).
    [99, 'Admin users', '/security/admins', 'security:view', true, true],
    [100, 'Roles', '/security/roles', 'security:view', true, true],
    [101, 'Permissions', '/security/permissions', 'security:view', true, true],
    [102, 'Admin invitations', '/security/invitations', 'admins:manage', true, true],
    [103, 'Audit logs', '/security/audit', 'audit:view', true, true],
    [104, 'Login attempts', '/security/login-attempts', 'security:view', true, true],
    [105, 'Security incidents', '/security/incidents', 'security:view', true, true],
    [106, 'Admin sessions', '/security/sessions', 'security:view', true, true],
    [107, 'Approval workflows', '/security/approval-workflows', 'security:view', true, true],
    [108, 'Data privacy and retention', '/security/privacy', 'security:view', true, true],
  ]),

  ...group('settings', [
    [109, 'Platform settings', '/settings', 'settings:view', true, true],
    [110, 'Payment gateway status', '/settings/payment-gateway', 'settings:view', true, true],
    [111, 'Firebase integration status', '/settings/firebase', 'settings:view', true, true],
    [112, 'Notification templates', '/settings/notification-templates', 'settings:manage', true, true],
    [113, 'Feature flags', '/settings/feature-flags', 'settings:manage', true, true],
    [114, 'API and system health', '/settings/health', 'settings:view', true, true],
    [115, 'Background jobs', '/settings/jobs', 'settings:view', true, true],
    [116, 'Maintenance mode', '/settings/maintenance', 'settings:manage', true, true],
  ]),
];

export const screenById = (id: string): Screen => {
  const screen = SCREENS.find((s) => s.id === id);
  if (!screen) throw new Error(`Unknown screen ${id}`);
  return screen;
};
