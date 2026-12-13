import { hasPermission, type Permission } from '../permissions/roles';
import { MODULES, SCREENS, type ModuleKey, type Screen } from '../routes/screens';

export interface NavGroup {
  module: ModuleKey;
  label: string;
  items: Screen[];
}

/** Sidebar groups for an admin: only screens their permissions allow, empty modules removed. */
export function navigationFor(permissions: readonly Permission[]): NavGroup[] {
  const groups = new Map<ModuleKey, Screen[]>();
  for (const s of SCREENS) {
    if (!s.nav || s.module === 'auth' || s.access.kind !== 'permission') continue;
    if (!hasPermission(permissions, s.access.permission)) continue;
    groups.set(s.module, [...(groups.get(s.module) ?? []), s]);
  }
  return [...groups].map(([module, items]) => ({ module, label: MODULES[module].label, items }));
}
