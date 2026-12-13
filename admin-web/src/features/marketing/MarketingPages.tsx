/**
 * Marketing and content, ADM-075–082. Data: backend/database/admin_marketing.sql (migration 0037).
 *
 * Nothing here reaches customers yet: the mobile app reads none of this content, coupons are not
 * redeemable, campaigns are drafts only and push notifications are read-only.
 */
import { useState, type ReactNode } from 'react';
import { Alert, Box, Button, Card, MenuItem, Stack, TextField, Typography } from '@mui/material';
import { adminData } from '../../api';
import { errorMessage } from '../../api/errors';
import { PageHeader } from '../../components/PageHeader';
import { SearchField } from '../../components/SearchField';
import { StatTile } from '../../components/StatTile';
import { StatusChip } from '../../components/StatusChip';
import { useListParams } from '../../hooks/useListParams';
import {
  DELIVERY_STATUSES,
  type Announcement,
  type Campaign,
  type CampaignAudience,
  type CampaignChannel,
  type CampaignInput,
  type Coupon,
  type Delivery,
  type DeliveryStatus,
  type Faq,
  type FaqAudience,
  type FaqInput,
  type FaqStatus,
  type FeaturedGround,
  type LegalDocument,
  type Promotion,
  type PromotionKind,
  type WindowState,
} from '../../types/engagement';
import { formatCount, formatDateTime, humanize } from '../../utils/format';
import { ConfirmDialog, DataTable, GroundPicker, Section, useAdminAction, useAdminQuery, type Column } from '../partners/ui';
import { CodeSelect, DateTimeField, formatMicros, fromLocalInput, OwnerPicker, StateChip, toLocalInput } from './common';

const NOT_IN_APP = 'The mobile app does not show this content yet; it is prepared here for a later, separately approved release.';

const windowText = (startsAt: string, endsAt: string | null) => `${formatDateTime(startsAt)} – ${endsAt ? formatDateTime(endsAt) : 'no end'}`;

function FormCard({ title, children, error, onSave, onCancel, valid, pending, saveLabel = 'Save' }: {
  title: string;
  children: ReactNode;
  error: unknown;
  onSave: () => void;
  onCancel: () => void;
  valid: boolean;
  pending: boolean;
  saveLabel?: string;
}) {
  return (
    <Card sx={{ p: 2, mb: 2 }} component="section" aria-label={title}>
      <Typography variant="h3" sx={{ mb: 2 }}>
        {title}
      </Typography>
      <Stack spacing={2}>{children}</Stack>
      {!!error && (
        <Alert severity="error" sx={{ mt: 2 }}>
          {errorMessage(error)}
        </Alert>
      )}
      <Stack direction="row" spacing={2} sx={{ mt: 2 }}>
        <Button variant="contained" disabled={!valid || pending} onClick={onSave}>
          {saveLabel}
        </Button>
        <Button onClick={onCancel} disabled={pending}>
          Cancel
        </Button>
      </Stack>
    </Card>
  );
}

const row = { direction: { xs: 'column', md: 'row' }, spacing: 2, sx: { alignItems: { md: 'flex-start' } } } as const;

// ---------- promotions and banners (ADM-075, 078) ----------

function PromotionForm({ kind, onClose }: { kind: PromotionKind; onClose: () => void }) {
  const [owner, setOwner] = useState<{ id: string; name: string } | null>(null);
  const [title, setTitle] = useState('');
  const [starts, setStarts] = useState(toLocalInput(new Date().toISOString()));
  const [ends, setEnds] = useState('');
  const save = useAdminAction((t, _: void) => adminData.createPromotion(t, { organizationId: owner!.id, title: title.trim(), kind, startsAt: fromLocalInput(starts)!, endsAt: fromLocalInput(ends)! }), onClose);
  const valid = !!owner && title.trim().length >= 3 && !!fromLocalInput(starts) && !!fromLocalInput(ends);
  return (
    <FormCard title={kind === 'BANNER' ? 'New banner' : 'New promotional offer'} error={save.error} onSave={() => save.mutate()} onCancel={onClose} valid={valid} pending={save.isPending}>
      <Stack {...row}>
        <OwnerPicker value={owner} onChange={setOwner} />
        <TextField label="Title" value={title} onChange={(e) => setTitle(e.target.value)} slotProps={{ htmlInput: { maxLength: 80 } }} sx={{ flex: 1 }} />
      </Stack>
      <Stack {...row}>
        <DateTimeField label="Starts" value={starts} onChange={setStarts} helperText="A future start schedules it" />
        <DateTimeField label="Ends" value={ends} onChange={setEnds} />
      </Stack>
      {kind === 'BANNER' && <Typography variant="body2" color="text.secondary">Banner images cannot be uploaded yet; the banner is saved without an image.</Typography>}
    </FormCard>
  );
}

function usePromotionEnd() {
  const [target, setTarget] = useState<Promotion | null>(null);
  const end = useAdminAction((t, reason: string | null) => adminData.endPromotion(t, target!.id, reason), () => setTarget(null));
  const scheduled = target?.state === 'SCHEDULED';
  const dialog = (
    <ConfirmDialog
      open={!!target}
      title={scheduled ? `Cancel ${target?.title}?` : `End ${target?.title} now?`}
      text={scheduled ? 'It has not started, so it is cancelled. This cannot be undone.' : 'It stops now. Ended promotions cannot be restarted; create a new one instead.'}
      confirmLabel={scheduled ? 'Cancel promotion' : 'End now'}
      color="warning"
      reason="optional"
      pending={end.isPending}
      error={end.error}
      onConfirm={(r) => end.mutate(r)}
      onClose={() => {
        end.reset();
        setTarget(null);
      }}
    />
  );
  return { setTarget, dialog };
}

function PromotionsTable({ kind, label, empty }: { kind: PromotionKind; label: string; empty: string }) {
  const { limit, page, offset, update, pick } = useListParams();
  const state = pick<WindowState>('state', ['SCHEDULED', 'LIVE', 'ENDED']);
  const list = useAdminQuery(['promotions', kind, { state, limit, page }], (t) => adminData.promotions(t, { kind, state, limit, offset }), { keepPrevious: true });
  const { setTarget, dialog } = usePromotionEnd();
  const columns: Column<Promotion>[] = [
    { label: 'Title', render: (p) => p.title },
    { label: 'Ground owner', render: (p) => p.owner.name },
    { label: 'Runs', render: (p) => windowText(p.startsAt, p.endsAt), nowrap: true },
    { label: 'State', render: (p) => <StateChip state={p.state} /> },
    ...(kind === 'OFFER' ? [{ label: 'Coupons', render: (p: Promotion) => formatCount(p.coupons), align: 'right' as const }] : []),
    ...(kind === 'BANNER' ? [{ label: 'Image', render: (p: Promotion) => (p.hasBanner ? 'Uploaded' : 'Not uploaded') }] : []),
    ...(list.data?.canManage
      ? [{ label: '', align: 'right' as const, render: (p: Promotion) => (p.state === 'LIVE' || p.state === 'SCHEDULED' ? <Button size="small" color="warning" onClick={() => setTarget(p)}>{p.state === 'LIVE' ? 'End' : 'Cancel'}</Button> : null) }]
      : []),
  ];
  return (
    <>
      {dialog}
      <DataTable
        label={label}
        query={list}
        columns={columns}
        rowKey={(p) => p.id}
        empty={empty}
        pagination={{ page, limit, update }}
        filters={<CodeSelect label="State" value={state} options={['SCHEDULED', 'LIVE', 'ENDED'] as const} allLabel="All" onChange={(v) => update({ state: v, page: null })} />}
      />
    </>
  );
}

function useCanManage() {
  // Every marketing list returns canManage; announcements is the cheapest.
  return useAdminQuery(['announcements'], (t) => adminData.announcements(t)).data?.canManage ?? false;
}

function AnnouncementForm({ onClose }: { onClose: () => void }) {
  const [title, setTitle] = useState('');
  const [body, setBody] = useState('');
  const [starts, setStarts] = useState(toLocalInput(new Date().toISOString()));
  const [ends, setEnds] = useState('');
  const save = useAdminAction((t, _: void) => adminData.createAnnouncement(t, { title: title.trim(), body: body.trim(), startsAt: fromLocalInput(starts)!, endsAt: fromLocalInput(ends)! }), onClose);
  const valid = title.trim().length >= 3 && body.trim().length >= 5 && !!fromLocalInput(starts) && !!fromLocalInput(ends);
  return (
    <FormCard title="New announcement" error={save.error} onSave={() => save.mutate()} onCancel={onClose} valid={valid} pending={save.isPending}>
      <TextField label="Title" value={title} onChange={(e) => setTitle(e.target.value)} slotProps={{ htmlInput: { maxLength: 80 } }} />
      <TextField label="Message" value={body} onChange={(e) => setBody(e.target.value)} multiline minRows={2} slotProps={{ htmlInput: { maxLength: 500 } }} helperText={`${body.trim().length}/500`} />
      <Stack {...row}>
        <DateTimeField label="Starts" value={starts} onChange={setStarts} />
        <DateTimeField label="Ends" value={ends} onChange={setEnds} />
      </Stack>
    </FormCard>
  );
}

function Announcements() {
  const list = useAdminQuery(['announcements'], (t) => adminData.announcements(t));
  const [adding, setAdding] = useState(false);
  const [target, setTarget] = useState<Announcement | null>(null);
  const end = useAdminAction((t, _: void) => adminData.endAnnouncement(t, target!.id), () => setTarget(null));
  const scheduled = target?.state === 'SCHEDULED';
  const columns: Column<Announcement>[] = [
    { label: 'Title', render: (a) => a.title },
    { label: 'Message', render: (a) => a.body },
    { label: 'Runs', render: (a) => windowText(a.startsAt, a.endsAt), nowrap: true },
    { label: 'State', render: (a) => <StateChip state={a.state} /> },
    ...(list.data?.canManage
      ? [{ label: '', align: 'right' as const, render: (a: Announcement) => (a.state !== 'ENDED' ? <Button size="small" color="warning" onClick={() => setTarget(a)}>{a.state === 'LIVE' ? 'End' : 'Withdraw'}</Button> : null) }]
      : []),
  ];
  return (
    <Section title="Announcements" action={list.data?.canManage && !adding ? <Button onClick={() => setAdding(true)}>New announcement</Button> : undefined}>
      {adding && <AnnouncementForm onClose={() => setAdding(false)} />}
      <DataTable label="Announcements" query={{ ...list, data: list.data?.items }} columns={columns} rowKey={(a) => a.id} empty="No announcements yet." />
      <ConfirmDialog
        open={!!target}
        title={scheduled ? `Withdraw ${target?.title}?` : `End ${target?.title} now?`}
        text={scheduled ? 'It has not started, so it is removed. Its text stays in the audit log.' : 'It stops showing now.'}
        confirmLabel={scheduled ? 'Withdraw' : 'End now'}
        color="warning"
        pending={end.isPending}
        error={end.error}
        onConfirm={() => end.mutate()}
        onClose={() => {
          end.reset();
          setTarget(null);
        }}
      />
    </Section>
  );
}

/** ADM-075. */
export function BannersPage() {
  const canManage = useCanManage();
  const [adding, setAdding] = useState(false);
  return (
    <>
      <PageHeader
        title="Home page banners"
        screenId="ADM-075"
        description={`Banner promotions for a ground owner, and text announcements. ${NOT_IN_APP}`}
        actions={canManage && !adding ? <Button variant="contained" onClick={() => setAdding(true)}>New banner</Button> : undefined}
      />
      {adding && <PromotionForm kind="BANNER" onClose={() => setAdding(false)} />}
      <Stack spacing={3}>
        <PromotionsTable kind="BANNER" label="Banners" empty="No banners yet." />
        <Announcements />
      </Stack>
    </>
  );
}

/** ADM-078. */
export function PromotionsPage() {
  const canManage = useCanManage();
  const [adding, setAdding] = useState(false);
  return (
    <>
      <PageHeader
        title="Promotional offers"
        screenId="ADM-078"
        description={`Offers a ground owner runs for a period. A future start schedules the offer; ending one is final. ${NOT_IN_APP}`}
        actions={canManage && !adding ? <Button variant="contained" onClick={() => setAdding(true)}>New offer</Button> : undefined}
      />
      {adding && <PromotionForm kind="OFFER" onClose={() => setAdding(false)} />}
      <PromotionsTable kind="OFFER" label="Promotional offers" empty="No offers yet." />
    </>
  );
}

// ---------- coupons (ADM-077) ----------

function CouponForm({ onClose }: { onClose: () => void }) {
  const offers = useAdminQuery(['promotions', 'OFFER', 'open'], (t) => adminData.promotions(t, { kind: 'OFFER', limit: 100 }));
  const open = (offers.data?.items ?? []).filter((p) => p.state === 'LIVE' || p.state === 'SCHEDULED');
  const [promotionId, setPromotionId] = useState('');
  const [code, setCode] = useState('');
  const [percent, setPercent] = useState('10');
  const [usage, setUsage] = useState('100');
  const save = useAdminAction(
    (t, _: void) => adminData.createCoupon(t, { promotionId, code: code.trim().toUpperCase(), discountBps: Math.round(Number(percent) * 100), usageLimit: Number(usage) }),
    onClose,
  );
  const valid = !!promotionId && /^[A-Z0-9]{4,20}$/.test(code.trim().toUpperCase()) && Number(percent) >= 1 && Number(percent) <= 50 && Number.isInteger(Number(usage)) && Number(usage) >= 1;
  return (
    <FormCard title="New coupon" error={save.error} onSave={() => save.mutate()} onCancel={onClose} valid={valid} pending={save.isPending} saveLabel="Create (not redeemable)">
      <Stack {...row}>
        <TextField select label="Offer" value={promotionId} onChange={(e) => setPromotionId(e.target.value)} sx={{ minWidth: 280 }} helperText={open.length ? undefined : 'Create a live or scheduled offer first'}>
          {open.map((p) => (
            <MenuItem key={p.id} value={p.id}>
              {p.title} · {p.owner.name}
            </MenuItem>
          ))}
        </TextField>
        <TextField label="Code" value={code} onChange={(e) => setCode(e.target.value.toUpperCase())} helperText="4 to 20 capital letters or digits" slotProps={{ htmlInput: { maxLength: 20 } }} />
        <TextField label="Discount (%)" type="number" value={percent} onChange={(e) => setPercent(e.target.value)} helperText="1 to 50" slotProps={{ htmlInput: { min: 1, max: 50 } }} />
        <TextField label="Usage limit" type="number" value={usage} onChange={(e) => setUsage(e.target.value)} slotProps={{ htmlInput: { min: 1, max: 100000 } }} />
      </Stack>
    </FormCard>
  );
}

const couponColumns: Column<Coupon>[] = [
  { label: 'Code', render: (c) => <Box sx={{ fontFamily: 'monospace' }}>{c.code}</Box> },
  { label: 'Discount', render: (c) => `${(c.discountBps / 100).toFixed(c.discountBps % 100 ? 2 : 0)}%`, align: 'right' },
  { label: 'Usage limit', render: (c) => formatCount(c.usageLimit), align: 'right' },
  { label: 'Offer', render: (c) => `${c.promotion.title} · ${c.promotion.owner.name}` },
  { label: 'Offer state', render: (c) => <StateChip state={c.promotion.state} /> },
  { label: 'Redeemable', render: () => <StateChip state="DISABLED" label="No (disabled)" /> },
  { label: 'Redemptions', render: (c) => formatCount(c.redemptions), align: 'right' },
];

/** ADM-077. */
export function CouponsPage() {
  const { limit, page, offset, update } = useListParams();
  const list = useAdminQuery(['coupons', { limit, page }], (t) => adminData.coupons(t, { limit, offset }), { keepPrevious: true });
  const [adding, setAdding] = useState(false);
  return (
    <>
      <PageHeader
        title="Coupons"
        screenId="ADM-077"
        description="Coupon codes attached to an offer."
        actions={list.data?.canManage && !adding ? <Button variant="contained" onClick={() => setAdding(true)}>New coupon</Button> : undefined}
      />
      <Alert severity="warning" sx={{ mb: 2 }}>
        Redemption is disabled. Coupons can be created and reviewed, but the booking engine does not apply them until the payments release gate is met.
      </Alert>
      {adding && <CouponForm onClose={() => setAdding(false)} />}
      <DataTable label="Coupons" query={list} columns={couponColumns} rowKey={(c) => c.id} empty="No coupons yet." pagination={{ page, limit, update }} />
    </>
  );
}

// ---------- featured grounds (ADM-076) ----------

function FeaturedForm({ entry, onClose }: { entry: FeaturedGround | null; onClose: () => void }) {
  const [ground, setGround] = useState<{ id: string; name: string } | null>(entry ? entry.ground : null);
  const [position, setPosition] = useState(String(entry?.position ?? 1));
  const [headline, setHeadline] = useState(entry?.headline ?? '');
  const [starts, setStarts] = useState(toLocalInput(entry?.startsAt ?? new Date().toISOString()));
  const [ends, setEnds] = useState(toLocalInput(entry?.endsAt));
  const save = useAdminAction((t, _: void) => {
    const common = { position: Number(position), headline: headline.trim() || null, endsAt: fromLocalInput(ends) };
    return entry ? adminData.changeFeatured(t, entry.id, { ...common, version: entry.version }) : adminData.addFeatured(t, { ...common, groundId: ground!.id, startsAt: fromLocalInput(starts)! });
  }, onClose);
  const valid = !!ground && Number.isInteger(Number(position)) && Number(position) >= 1 && Number(position) <= 100 && (!!entry || !!fromLocalInput(starts));
  return (
    <FormCard title={entry ? `Edit ${entry.ground.name}` : 'Feature a ground'} error={save.error} onSave={() => save.mutate()} onCancel={onClose} valid={valid} pending={save.isPending}>
      <Stack {...row}>
        {entry ? <TextField label="Ground" value={entry.ground.name} disabled /> : <GroundPicker value={ground} onChange={setGround} />}
        <TextField label="Position" type="number" value={position} onChange={(e) => setPosition(e.target.value)} helperText="1 is shown first" slotProps={{ htmlInput: { min: 1, max: 100 } }} sx={{ width: 140 }} />
        <TextField label="Headline (optional)" value={headline} onChange={(e) => setHeadline(e.target.value)} slotProps={{ htmlInput: { maxLength: 120 } }} sx={{ flex: 1 }} />
      </Stack>
      <Stack {...row}>
        {!entry && <DateTimeField label="Featured from" value={starts} onChange={setStarts} />}
        <DateTimeField label="Until (optional)" value={ends} onChange={setEnds} helperText="Empty: until ended" />
      </Stack>
    </FormCard>
  );
}

/** ADM-076. */
export function FeaturedGroundsPage() {
  const { update, pick } = useListParams();
  const view = pick('view', ['ENDED'] as const);
  const list = useAdminQuery(['featured', view], (t) => adminData.featuredGrounds(t, view !== 'ENDED'));
  const [editing, setEditing] = useState<FeaturedGround | 'new' | null>(null);
  const [target, setTarget] = useState<FeaturedGround | null>(null);
  const end = useAdminAction((t, _: void) => adminData.endFeatured(t, target!.id, target!.version), () => setTarget(null));
  const canManage = list.data?.canManage ?? false;
  const columns: Column<FeaturedGround>[] = [
    { label: 'Position', render: (f) => f.position, align: 'right' },
    { label: 'Ground', render: (f) => <>{f.ground.name}{!f.ground.active && <Typography component="span" variant="caption" color="error"> (inactive)</Typography>}</> },
    { label: 'Owner', render: (f) => f.owner.name },
    { label: 'Headline', render: (f) => f.headline ?? '—' },
    { label: 'Featured', render: (f) => windowText(f.startsAt, f.endsAt), nowrap: true },
    { label: 'State', render: (f) => <StateChip state={f.state} /> },
    ...(canManage && view !== 'ENDED'
      ? [{
          label: '',
          align: 'right' as const,
          render: (f: FeaturedGround) => (
            <Stack direction="row" spacing={1} sx={{ justifyContent: 'flex-end' }}>
              <Button size="small" onClick={() => setEditing(f)}>Edit</Button>
              <Button size="small" color="warning" onClick={() => setTarget(f)}>End</Button>
            </Stack>
          ),
        }]
      : []),
  ];
  return (
    <>
      <PageHeader
        title="Featured grounds"
        screenId="ADM-076"
        description={`Grounds to highlight, in order. A ground is featured at most once at any time. ${NOT_IN_APP}`}
        actions={canManage && !editing ? <Button variant="contained" onClick={() => setEditing('new')}>Feature a ground</Button> : undefined}
      />
      {editing && <FeaturedForm key={editing === 'new' ? 'new' : editing.id} entry={editing === 'new' ? null : editing} onClose={() => setEditing(null)} />}
      <DataTable
        label="Featured grounds"
        query={{ ...list, data: list.data?.items }}
        columns={columns}
        rowKey={(f) => f.id}
        empty={view === 'ENDED' ? 'Nothing has ended yet.' : 'No ground is featured.'}
        filters={<CodeSelect label="Show" value={view ?? 'CURRENT'} options={['CURRENT', 'ENDED'] as const} labels={{ CURRENT: 'Live and scheduled', ENDED: 'Ended' }} onChange={(v) => update({ view: v === 'ENDED' ? 'ENDED' : null })} />}
      />
      <ConfirmDialog
        open={!!target}
        title={`Stop featuring ${target?.ground.name}?`}
        text={target?.state === 'SCHEDULED' ? 'It has not started, so it will not be featured.' : 'It stops being featured now.'}
        confirmLabel="End"
        color="warning"
        pending={end.isPending}
        error={end.error}
        onConfirm={() => end.mutate()}
        onClose={() => {
          end.reset();
          setTarget(null);
        }}
      />
    </>
  );
}

// ---------- campaigns (ADM-079): drafts only ----------

const CHANNELS = ['PUSH', 'EMAIL', 'SMS', 'WHATSAPP'] as const;
const AUDIENCES = ['ALL_CUSTOMERS', 'RECENT_BOOKERS', 'LAPSED_CUSTOMERS', 'CITY'] as const;
const AUDIENCE_LABELS: Record<CampaignAudience, string> = {
  ALL_CUSTOMERS: 'All customers',
  RECENT_BOOKERS: 'Booked in the last 30 days',
  LAPSED_CUSTOMERS: 'No booking in 90 days',
  CITY: 'Customers in a city',
};

function CampaignForm({ entry, cities, onClose }: { entry: Campaign | null; cities: { id: string; name: string }[]; onClose: () => void }) {
  const [name, setName] = useState(entry?.name ?? '');
  const [channel, setChannel] = useState<CampaignChannel>(entry?.channel ?? 'PUSH');
  const [audience, setAudience] = useState<CampaignAudience>(entry?.audience ?? 'ALL_CUSTOMERS');
  const [cityId, setCityId] = useState(entry?.city?.id ?? '');
  const [title, setTitle] = useState(entry?.title ?? '');
  const [body, setBody] = useState(entry?.body ?? '');
  const [planned, setPlanned] = useState(toLocalInput(entry?.plannedFor));
  const input: CampaignInput = {
    version: entry?.version ?? null,
    name: name.trim(),
    channel,
    audience,
    cityId: audience === 'CITY' ? cityId || null : null,
    title: title.trim(),
    body: body.trim(),
    plannedFor: fromLocalInput(planned),
    status: 'DRAFT',
  };
  const save = useAdminAction((t, _: void) => adminData.saveCampaign(t, entry?.id ?? null, input), onClose);
  const valid = input.name.length >= 3 && input.title.length >= 3 && input.body.length >= 5 && (audience !== 'CITY' || !!cityId);
  return (
    <FormCard title={entry ? `Edit ${entry.name}` : 'New campaign draft'} error={save.error} onSave={() => save.mutate()} onCancel={onClose} valid={valid} pending={save.isPending} saveLabel="Save draft">
      <Stack {...row}>
        <TextField label="Name" value={name} onChange={(e) => setName(e.target.value)} slotProps={{ htmlInput: { maxLength: 80 } }} sx={{ flex: 1 }} />
        <CodeSelect label="Channel" value={channel} options={CHANNELS} labels={{ SMS: 'SMS', WHATSAPP: 'WhatsApp' }} onChange={(v) => setChannel(v ?? 'PUSH')} minWidth={140} />
        <CodeSelect label="Audience" value={audience} options={AUDIENCES} labels={AUDIENCE_LABELS} onChange={(v) => setAudience(v ?? 'ALL_CUSTOMERS')} minWidth={240} />
        {audience === 'CITY' && (
          <CodeSelect label="City" value={cityId || null} options={cities.map((c) => c.id)} labels={Object.fromEntries(cities.map((c) => [c.id, c.name]))} onChange={(v) => setCityId(v ?? '')} />
        )}
      </Stack>
      <TextField label="Message title" value={title} onChange={(e) => setTitle(e.target.value)} slotProps={{ htmlInput: { maxLength: 80 } }} />
      <TextField label="Message" value={body} onChange={(e) => setBody(e.target.value)} multiline minRows={3} slotProps={{ htmlInput: { maxLength: 1000 } }} helperText={`${body.trim().length}/1000`} />
      <DateTimeField label="Planned for (optional)" value={planned} onChange={setPlanned} helperText="For planning only. Nothing is sent." />
    </FormCard>
  );
}

/** ADM-079. */
export function CampaignsPage() {
  const { update, pick } = useListParams();
  const status = pick('status', ['DRAFT', 'ARCHIVED'] as const);
  const list = useAdminQuery(['campaigns', status], (t) => adminData.campaigns(t, status));
  const [editing, setEditing] = useState<Campaign | 'new' | null>(null);
  const [target, setTarget] = useState<Campaign | null>(null);
  const archive = useAdminAction(
    (t, _: void) => adminData.saveCampaign(t, target!.id, { ...target!, cityId: target!.city?.id ?? null, status: 'ARCHIVED' }),
    () => setTarget(null),
  );
  const canManage = list.data?.canManage ?? false;
  const columns: Column<Campaign>[] = [
    { label: 'Name', render: (c) => c.name },
    { label: 'Channel', render: (c) => (c.channel === 'SMS' ? 'SMS' : c.channel === 'WHATSAPP' ? 'WhatsApp' : humanize(c.channel)) },
    { label: 'Audience', render: (c) => (c.audience === 'CITY' ? `Customers in ${c.city?.name ?? 'a city'}` : AUDIENCE_LABELS[c.audience]) },
    { label: 'Message', render: (c) => <><Typography variant="body2" sx={{ fontWeight: 600 }}>{c.title}</Typography><Typography variant="body2" color="text.secondary">{c.body}</Typography></> },
    { label: 'Planned for', render: (c) => formatDateTime(c.plannedFor), nowrap: true },
    { label: 'Status', render: (c) => <StateChip state={c.status} /> },
    { label: 'Updated', render: (c) => `${formatDateTime(c.updatedAt)}${c.updatedBy ? ` · ${c.updatedBy}` : ''}`, nowrap: true },
    ...(canManage
      ? [{
          label: '',
          align: 'right' as const,
          render: (c: Campaign) =>
            c.status === 'DRAFT' ? (
              <Stack direction="row" spacing={1} sx={{ justifyContent: 'flex-end' }}>
                <Button size="small" onClick={() => setEditing(c)}>Edit</Button>
                <Button size="small" color="warning" onClick={() => setTarget(c)}>Archive</Button>
              </Stack>
            ) : null,
        }]
      : []),
  ];
  return (
    <>
      <PageHeader
        title="Campaigns"
        screenId="ADM-079"
        description="Plan messages to customers as drafts."
        actions={canManage && !editing ? <Button variant="contained" onClick={() => setEditing('new')}>New draft</Button> : undefined}
      />
      <Alert severity="info" sx={{ mb: 2 }}>
        Campaigns are drafts only. Nothing is sent to customers from here, on any channel.
      </Alert>
      {editing && <CampaignForm key={editing === 'new' ? 'new' : editing.id} entry={editing === 'new' ? null : editing} cities={list.data?.cities ?? []} onClose={() => setEditing(null)} />}
      <DataTable
        label="Campaigns"
        query={{ ...list, data: list.data?.items }}
        columns={columns}
        rowKey={(c) => c.id}
        empty="No campaigns yet."
        filters={<CodeSelect label="Status" value={status} options={['DRAFT', 'ARCHIVED'] as const} allLabel="All" onChange={(v) => update({ status: v })} />}
      />
      <ConfirmDialog
        open={!!target}
        title={`Archive ${target?.name}?`}
        text="Archived drafts can no longer be edited."
        confirmLabel="Archive"
        color="warning"
        pending={archive.isPending}
        error={archive.error}
        onConfirm={() => archive.mutate()}
        onClose={() => {
          archive.reset();
          setTarget(null);
        }}
      />
    </>
  );
}

// ---------- push notifications (ADM-080): read-only ----------

const deliveryLabel = (s: DeliveryStatus) => (s === 'UNKNOWN' ? 'Needs review' : humanize(s));

const deliveryColumns: Column<Delivery>[] = [
  { label: 'Created', render: (d) => formatDateTime(d.createdAt), nowrap: true },
  { label: 'Message', render: (d) => <><Typography variant="body2" sx={{ fontWeight: 600 }}>{d.notification.title}</Typography><Typography variant="caption" color="text.secondary">{humanize(d.notification.eventType)}</Typography></> },
  { label: 'Customer', render: (d) => d.notification.customer.displayName },
  { label: 'Recipient', render: (d) => d.recipient ?? '—', nowrap: true },
  { label: 'Booking', render: (d) => <Box sx={{ fontFamily: 'monospace', fontSize: 12 }}>{d.notification.bookingRef ?? '—'}</Box> },
  { label: 'Channel', render: (d) => (d.channel === 'WHATSAPP' ? 'WhatsApp' : humanize(d.channel)) },
  { label: 'Status', render: (d) => (d.needsReview ? <StateChip state="HIGH" label="Needs review" /> : <StatusChip status={d.status} />) },
  { label: 'Attempts', render: (d) => d.attempts, align: 'right' },
  { label: 'Error', render: (d) => (d.errorCode ? <Box sx={{ fontFamily: 'monospace', fontSize: 12 }}>{d.errorCode}</Box> : '—') },
  { label: 'Estimated cost', render: (d) => formatMicros(d.estimatedCostMicros), align: 'right' },
];

/** ADM-080. */
export function PushNotificationsPage() {
  const { params, limit, page, offset, update, pick } = useListParams();
  const q = params.get('q') ?? '';
  const status = pick<DeliveryStatus>('status', DELIVERY_STATUSES);
  const list = useAdminQuery(['notifications', { q, status, limit, page }], (t) => adminData.notifications(t, { q, status, limit, offset }), { keepPrevious: true });
  const counts = list.data?.counts;
  return (
    <>
      <PageHeader
        title="Push notifications"
        screenId="ADM-080"
        description="Booking messages sent to customers and how each delivery went. Read-only: sending and retries are handled by the notification worker, not from here."
      />
      <Box sx={{ display: 'grid', gap: 2, gridTemplateColumns: { xs: '1fr 1fr', md: 'repeat(4, 1fr)' }, mb: 2 }}>
        <StatTile label="Delivered or read" value={counts ? formatCount(counts.DELIVERED + counts.READ) : '—'} loading={list.isLoading} />
        <StatTile label="Needs review" value={counts ? formatCount(counts.UNKNOWN) : '—'} hint="The provider call may or may not have gone out" loading={list.isLoading} />
        <StatTile label="Failed" value={counts ? formatCount(counts.FAILED) : '—'} loading={list.isLoading} />
        <StatTile label="Estimated cost (filtered)" value={list.data ? formatMicros(list.data.estimatedCostMicros) : '—'} hint="Estimated, not billed" loading={list.isLoading} />
      </Box>
      <DataTable
        label="Deliveries"
        query={list}
        columns={deliveryColumns}
        rowKey={(d) => d.id}
        empty={q || status ? 'No deliveries match these filters.' : 'No notifications have been sent yet.'}
        pagination={{ page, limit, update }}
        filters={
          <>
            <SearchField value={q} onCommit={(v) => update({ q: v, page: null })} placeholder="Title, customer or DEMO- booking reference" />
            <CodeSelect
              label="Status"
              value={status}
              options={DELIVERY_STATUSES}
              labels={Object.fromEntries(DELIVERY_STATUSES.map((s) => [s, `${deliveryLabel(s)}${counts ? ` (${counts[s]})` : ''}`])) as Record<DeliveryStatus, string>}
              allLabel="All"
              onChange={(v) => update({ status: v, page: null })}
            />
          </>
        }
      />
    </>
  );
}

// ---------- FAQs (ADM-081) ----------

function FaqForm({ entry, onClose }: { entry: Faq | null; onClose: () => void }) {
  const [audience, setAudience] = useState<FaqAudience>(entry?.audience ?? 'CUSTOMER');
  const [category, setCategory] = useState(entry?.category ?? '');
  const [question, setQuestion] = useState(entry?.question ?? '');
  const [answer, setAnswer] = useState(entry?.answer ?? '');
  const [position, setPosition] = useState(String(entry?.position ?? 1));
  const [status, setStatus] = useState<FaqStatus>(entry?.status ?? 'DRAFT');
  const input: FaqInput = { version: entry?.version ?? null, audience, category: category.trim(), question: question.trim(), answer: answer.trim(), position: Number(position), status };
  const save = useAdminAction((t, _: void) => adminData.saveFaq(t, entry?.id ?? null, input), onClose);
  const valid = input.category.length >= 2 && input.question.length >= 5 && input.answer.length >= 5 && Number.isInteger(input.position) && input.position >= 1 && input.position <= 1000;
  return (
    <FormCard title={entry ? 'Edit FAQ' : 'New FAQ'} error={save.error} onSave={() => save.mutate()} onCancel={onClose} valid={valid} pending={save.isPending}>
      <Stack {...row}>
        <CodeSelect label="For" value={audience} options={['CUSTOMER', 'OWNER'] as const} labels={{ CUSTOMER: 'Customers', OWNER: 'Ground owners' }} onChange={(v) => setAudience(v ?? 'CUSTOMER')} minWidth={160} />
        <TextField label="Category" value={category} onChange={(e) => setCategory(e.target.value)} slotProps={{ htmlInput: { maxLength: 40 } }} />
        <TextField label="Position" type="number" value={position} onChange={(e) => setPosition(e.target.value)} slotProps={{ htmlInput: { min: 1, max: 1000 } }} sx={{ width: 120 }} />
        <CodeSelect label="Status" value={status} options={['DRAFT', 'PUBLISHED', 'ARCHIVED'] as const} onChange={(v) => setStatus(v ?? 'DRAFT')} minWidth={150} />
      </Stack>
      <TextField label="Question" value={question} onChange={(e) => setQuestion(e.target.value)} slotProps={{ htmlInput: { maxLength: 200 } }} />
      <TextField label="Answer" value={answer} onChange={(e) => setAnswer(e.target.value)} multiline minRows={3} slotProps={{ htmlInput: { maxLength: 2000 } }} helperText={`${answer.trim().length}/2000`} />
    </FormCard>
  );
}

/** ADM-081. */
export function FaqsPage() {
  const { update, pick } = useListParams();
  const audience = pick<FaqAudience>('audience', ['CUSTOMER', 'OWNER']);
  const status = pick<FaqStatus>('status', ['DRAFT', 'PUBLISHED', 'ARCHIVED']);
  const list = useAdminQuery(['faqs', audience, status], (t) => adminData.faqs(t, { audience, status }));
  const [editing, setEditing] = useState<Faq | 'new' | null>(null);
  const canManage = list.data?.canManage ?? false;
  const columns: Column<Faq>[] = [
    { label: 'For', render: (f) => (f.audience === 'CUSTOMER' ? 'Customers' : 'Ground owners') },
    { label: 'Category', render: (f) => f.category },
    { label: '#', render: (f) => f.position, align: 'right' },
    { label: 'Question and answer', render: (f) => <><Typography variant="body2" sx={{ fontWeight: 600 }}>{f.question}</Typography><Typography variant="body2" color="text.secondary">{f.answer}</Typography></> },
    { label: 'Status', render: (f) => <StateChip state={f.status} /> },
    ...(canManage ? [{ label: '', align: 'right' as const, render: (f: Faq) => <Button size="small" onClick={() => setEditing(f)}>Edit</Button> }] : []),
  ];
  return (
    <>
      <PageHeader
        title="FAQs"
        screenId="ADM-081"
        description={`Questions and answers for customers and ground owners. Archive an FAQ by setting its status to archived. ${NOT_IN_APP}`}
        actions={canManage && !editing ? <Button variant="contained" onClick={() => setEditing('new')}>New FAQ</Button> : undefined}
      />
      {editing && <FaqForm key={editing === 'new' ? 'new' : editing.id} entry={editing === 'new' ? null : editing} onClose={() => setEditing(null)} />}
      <DataTable
        label="FAQs"
        query={{ ...list, data: list.data?.items }}
        columns={columns}
        rowKey={(f) => f.id}
        empty="No FAQs match."
        filters={
          <>
            <CodeSelect label="For" value={audience} options={['CUSTOMER', 'OWNER'] as const} labels={{ CUSTOMER: 'Customers', OWNER: 'Ground owners' }} allLabel="Everyone" onChange={(v) => update({ audience: v })} />
            <CodeSelect label="Status" value={status} options={['DRAFT', 'PUBLISHED', 'ARCHIVED'] as const} allLabel="Not archived" onChange={(v) => update({ status: v })} />
          </>
        }
      />
    </>
  );
}

// ---------- terms and privacy (ADM-082): read-only ----------

const legalColumns: Column<LegalDocument>[] = [
  { label: 'Document', render: (d) => humanize(d.kind) },
  { label: 'Version', render: (d) => <Box sx={{ fontFamily: 'monospace' }}>{d.version}</Box> },
  { label: 'Effective from', render: (d) => formatDateTime(d.effectiveAt), nowrap: true },
  { label: 'State', render: (d) => <StateChip state={d.state} /> },
  { label: 'Acceptances', render: (d) => formatCount(d.acceptances), align: 'right' },
  { label: 'File', render: (d) => (d.file.mimeType ? `${d.file.mimeType}${d.file.sizeBytes ? ` · ${Math.round(d.file.sizeBytes / 1024)} KB` : ''}${d.file.scanStatus ? ` · ${humanize(d.file.scanStatus)}` : ''}` : '—') },
];

/** ADM-082. */
export function LegalDocumentsPage() {
  const list = useAdminQuery(['legal-documents'], (t) => adminData.legalDocuments(t));
  return (
    <>
      <PageHeader
        title="Terms and privacy policy"
        screenId="ADM-082"
        description="Published versions of the terms of use and privacy policy, and how many customers accepted each."
      />
      <Alert severity="info" sx={{ mb: 2 }}>
        Read-only. A new version needs its signed document file, and document uploads are not available yet. Existing versions are never edited.
      </Alert>
      <DataTable label="Legal documents" query={list} columns={legalColumns} rowKey={(d) => d.id} empty="No terms or privacy policy versions have been published yet." />
    </>
  );
}
