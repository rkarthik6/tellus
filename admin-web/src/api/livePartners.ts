import type { Page } from '../types/admin';
import type {
  AdminPartnersApi,
  ApplicationDetail,
  ApplicationSummary,
  Closure,
  GroundCalendar,
  GroundDetail,
  GroundSummary,
  OwnerDetail,
  OwnerSummary,
  PayoutAccount,
  PriceRow,
} from '../types/partners';
import type { Query } from './http';

type Call = <T>(method: string, path: string, opts?: { token?: string; body?: unknown; query?: Query }) => Promise<T>;

const id = encodeURIComponent;

/** HTTP adapter for owners and grounds (backend/app/admin_partner_api.py). */
export function createLivePartners(call: Call): AdminPartnersApi {
  return {
    owners: (token, q) =>
      call<Page<OwnerSummary>>('GET', '/owners', { token, query: { status: q.status, q: q.q?.trim(), limit: q.limit, offset: q.offset } }),
    owner: (token, ownerId) => call<OwnerDetail>('GET', `/owners/${id(ownerId)}`, { token }),
    applications: (token, q) =>
      call<Page<ApplicationSummary>>('GET', '/owners/applications', {
        token,
        query: { status: q.status, q: q.q?.trim(), limit: q.limit, offset: q.offset },
      }),
    application: (token, appId) => call<ApplicationDetail>('GET', `/owners/applications/${id(appId)}`, { token }),
    decideApplication: (token, appId, decision, reason, platformOwned = false) =>
      call<ApplicationSummary>('POST', `/owners/applications/${id(appId)}/decision`, {
        token,
        body: { decision, reason, platform_owned: platformOwned },
      }),
    setOwnerPlatform: (token, ownerId, platformOwned, reason) =>
      call<OwnerSummary>('PUT', `/owners/${id(ownerId)}/platform`, { token, body: { platform_owned: platformOwned, reason } }),
    payoutAccounts: (token, q) => call<Page<PayoutAccount>>('GET', '/owners/payout-accounts', { token, query: { limit: q.limit, offset: q.offset } }),
    grounds: (token, q) =>
      call<Page<GroundSummary>>('GET', '/grounds', {
        token,
        query: { view: q.view, q: q.q?.trim(), verification: q.verification, limit: q.limit, offset: q.offset },
      }),
    ground: (token, groundId) => call<GroundDetail>('GET', `/grounds/${id(groundId)}`, { token }),
    verifyGround: (token, groundId, decision, reason) =>
      call<GroundSummary>('POST', `/grounds/${id(groundId)}/verification`, { token, body: { decision, reason } }),
    setGroundActive: (token, groundId, active, reason) =>
      call<GroundSummary>('POST', `/grounds/${id(groundId)}/active`, { token, body: { active, reason } }),
    removeGroundImage: (token, groundId, label, reason) =>
      call<GroundSummary>('POST', `/grounds/${id(groundId)}/images/remove`, { token, body: { label, reason } }),
    setGroundFacilities: (token, groundId, labels) => call<GroundSummary>('PUT', `/grounds/${id(groundId)}/facilities`, { token, body: { labels } }),
    renameArea: (token, groundId, areaId, name) => call<GroundDetail>('PUT', `/grounds/${id(groundId)}/areas/${id(areaId)}`, { token, body: { name } }),
    setGroundHours: (token, groundId, hours) => call<GroundDetail>('PUT', `/grounds/${id(groundId)}/hours`, { token, body: { hours } }),
    closures: (token, q) =>
      call<Page<Closure>>('GET', '/grounds/closures', { token, query: { view: q.view, ground: q.ground, limit: q.limit, offset: q.offset } }),
    createClosure: (token, groundId, startsAt, endsAt, reason) =>
      call<Closure[]>('POST', `/grounds/${id(groundId)}/closures`, { token, body: { startsAt, endsAt, reason } }),
    releaseClosure: (token, blockId) => call<Closure>('POST', `/grounds/closures/${id(blockId)}/release`, { token }),
    groundCalendar: (token, groundId, day) => call<GroundCalendar>('GET', `/grounds/${id(groundId)}/calendar`, { token, query: { day } }),
    pricing: (token, q) =>
      call<Page<PriceRow> & { medianMinor: number | null }>('GET', '/grounds/pricing', {
        token,
        query: { flag: q.flag, q: q.q?.trim(), limit: q.limit, offset: q.offset },
      }),
  };
}
