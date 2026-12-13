import type { AdminMarketingApi, AdminSupportApi } from '../types/engagement';
import type { Query } from './http';

type Call = <T>(method: string, path: string, opts?: { token?: string; body?: unknown; query?: Query }) => Promise<T>;

const enc = encodeURIComponent;

/** HTTP adapter for marketing and content (backend/app/admin_engagement_api.py, migration 0037). */
export function createLiveMarketing(call: Call): AdminMarketingApi {
  return {
    marketingOwners: (token, q) => call('GET', '/marketing/owners', { token, query: { q: q.trim() } }),
    promotions: (token, q) => call('GET', '/marketing/promotions', { token, query: { kind: q.kind, state: q.state, limit: q.limit, offset: q.offset } }),
    createPromotion: (token, input) => call('POST', '/marketing/promotions', { token, body: input }),
    endPromotion: (token, id, reason) => call('POST', `/marketing/promotions/${enc(id)}/end`, { token, body: { reason } }),
    coupons: (token, q) => call('GET', '/marketing/coupons', { token, query: { limit: q.limit, offset: q.offset } }),
    createCoupon: (token, input) => call('POST', '/marketing/coupons', { token, body: input }),
    announcements: (token) => call('GET', '/marketing/announcements', { token }),
    createAnnouncement: (token, input) => call('POST', '/marketing/announcements', { token, body: input }),
    endAnnouncement: (token, id) => call('POST', `/marketing/announcements/${enc(id)}/end`, { token }),
    featuredGrounds: (token, current) => call('GET', '/marketing/featured', { token, query: { current: String(current) } }),
    addFeatured: (token, input) => call('POST', '/marketing/featured', { token, body: input }),
    changeFeatured: (token, id, input) => call('PUT', `/marketing/featured/${enc(id)}`, { token, body: input }),
    endFeatured: (token, id, version) => call('POST', `/marketing/featured/${enc(id)}/end`, { token, body: { version } }),
    campaigns: (token, status) => call('GET', '/marketing/campaigns', { token, query: { status } }),
    saveCampaign: (token, id, input) =>
      id ? call('PUT', `/marketing/campaigns/${enc(id)}`, { token, body: input }) : call('POST', '/marketing/campaigns', { token, body: input }),
    faqs: (token, q) => call('GET', '/marketing/faqs', { token, query: { audience: q.audience, status: q.status } }),
    saveFaq: (token, id, input) => (id ? call('PUT', `/marketing/faqs/${enc(id)}`, { token, body: input }) : call('POST', '/marketing/faqs', { token, body: input })),
    legalDocuments: (token) => call('GET', '/marketing/legal-documents', { token }),
    notifications: (token, q) =>
      call('GET', '/marketing/notifications', { token, query: { status: q.status, channel: q.channel, q: q.q?.trim(), limit: q.limit, offset: q.offset } }),
  };
}

/** HTTP adapter for customer support (backend/app/admin_engagement_api.py, migration 0038). */
export function createLiveSupport(call: Call): AdminSupportApi {
  return {
    supportDashboard: (token) => call('GET', '/support/dashboard', { token }),
    supportTickets: (token, q) =>
      q.queue
        ? call('GET', `/support/queues/${enc(q.queue)}`, { token, query: { limit: q.limit, offset: q.offset } })
        : call('GET', '/support/tickets', { token, query: { category: q.category, view: q.view, q: q.q?.trim(), limit: q.limit, offset: q.offset } }),
    supportTicket: (token, id) => call('GET', `/support/tickets/${enc(id)}`, { token }),
    supportAssignees: (token) => call('GET', '/support/assignees', { token }),
    createTicket: (token, input) => call('POST', '/support/tickets', { token, body: input }),
    updateTicket: (token, id, change) => call('PUT', `/support/tickets/${enc(id)}`, { token, body: change }),
    addTicketMessage: (token, id, kind, body) => call('POST', `/support/tickets/${enc(id)}/messages`, { token, body: { kind, body } }),
    flagTicket: (token, id, flags) => call('PUT', `/support/tickets/${enc(id)}/flags`, { token, body: flags }),
    supportReviews: (token, q) => call('GET', '/support/reviews', { token, query: { view: q.view, rating: q.rating, limit: q.limit, offset: q.offset } }),
    moderateReview: (token, r, action, reason) =>
      call('POST', `/support/reviews/${enc(r.organizationId)}/${enc(r.id)}/moderate`, { token, body: { action, reason } }),
  };
}
