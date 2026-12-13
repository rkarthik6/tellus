/**
 * Admin roles and permissions.
 *
 * This mirrors what the backend must enforce. The frontend uses it only to hide
 * navigation and controls an admin cannot use. It is never a security boundary:
 * every admin API must check permissions server-side.
 */

export const PERMISSIONS = [
  'dashboard:view',
  'users:view',
  'users:manage',
  'owners:view',
  'owners:verify',
  'owners:manage',
  'grounds:view',
  'grounds:verify',
  'grounds:manage',
  'bookings:view',
  'bookings:manage',
  'finance:view',
  'finance:initiate',
  'finance:approve',
  'finance:configure',
  'masters:view',
  'masters:manage',
  'marketing:view',
  'marketing:manage',
  'support:view',
  'support:manage',
  'reports:view',
  'reports:export',
  'audit:view',
  'security:view',
  'security:manage',
  'admins:manage',
  'settings:view',
  'settings:manage',
] as const;

export type Permission = (typeof PERMISSIONS)[number];

export const ROLES = [
  'SUPER_ADMIN',
  'OPERATIONS_ADMIN',
  'VERIFICATION_ADMIN',
  'FINANCE_ADMIN',
  'SUPPORT_ADMIN',
  'MARKETING_ADMIN',
  'SECURITY_ADMIN',
  'AUDITOR',
] as const;

export type AdminRole = (typeof ROLES)[number];

export const ROLE_LABELS: Record<AdminRole, string> = {
  SUPER_ADMIN: 'Super Admin',
  OPERATIONS_ADMIN: 'Operations Admin',
  VERIFICATION_ADMIN: 'Verification Admin',
  FINANCE_ADMIN: 'Finance Admin',
  SUPPORT_ADMIN: 'Support Admin',
  MARKETING_ADMIN: 'Marketing Admin',
  SECURITY_ADMIN: 'Security Admin',
  AUDITOR: 'Auditor',
};

/**
 * Super Admin manages platform configuration and permissions. It does not get
 * finance:approve, so it cannot act as the checker in maker-checker flows
 * unless a Finance Admin role is also assigned to a different person.
 */
export const ROLE_PERMISSIONS: Record<AdminRole, readonly Permission[]> = {
  SUPER_ADMIN: [
    'dashboard:view',
    'users:view',
    'owners:view',
    'grounds:view',
    'bookings:view',
    'finance:view',
    'masters:view',
    'masters:manage',
    'marketing:view',
    'support:view',
    'reports:view',
    'audit:view',
    'security:view',
    'security:manage',
    'admins:manage',
    'settings:view',
    'settings:manage',
  ],
  OPERATIONS_ADMIN: [
    'dashboard:view',
    'users:view',
    'users:manage',
    'owners:view',
    'owners:manage',
    'grounds:view',
    'grounds:manage',
    'bookings:view',
    'bookings:manage',
    'masters:view',
    'reports:view',
  ],
  VERIFICATION_ADMIN: [
    'dashboard:view',
    'owners:view',
    'owners:verify',
    'grounds:view',
    'grounds:verify',
  ],
  FINANCE_ADMIN: [
    'dashboard:view',
    'bookings:view',
    'finance:view',
    'finance:initiate',
    'finance:approve',
    'finance:configure',
    'masters:view',
    'reports:view',
    'reports:export',
  ],
  SUPPORT_ADMIN: [
    'dashboard:view',
    'users:view',
    'bookings:view',
    'grounds:view',
    'support:view',
    'support:manage',
  ],
  MARKETING_ADMIN: [
    'dashboard:view',
    'grounds:view',
    'marketing:view',
    'marketing:manage',
    'reports:view',
  ],
  SECURITY_ADMIN: [
    'dashboard:view',
    'audit:view',
    'security:view',
    'security:manage',
    'settings:view',
  ],
  AUDITOR: [
    'dashboard:view',
    'users:view',
    'owners:view',
    'grounds:view',
    'bookings:view',
    'finance:view',
    'masters:view',
    'support:view',
    'reports:view',
    'audit:view',
    'security:view',
    'settings:view',
  ],
};

export function permissionsForRoles(roles: readonly AdminRole[]): Permission[] {
  const set = new Set<Permission>();
  for (const role of roles) for (const p of ROLE_PERMISSIONS[role]) set.add(p);
  return PERMISSIONS.filter((p) => set.has(p));
}

export function hasPermission(granted: readonly Permission[], required: Permission | undefined): boolean {
  return required === undefined || granted.includes(required);
}
