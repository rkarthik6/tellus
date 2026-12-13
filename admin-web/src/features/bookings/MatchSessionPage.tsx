import { useEffect } from 'react';
import { Link as RouterLink, useParams } from 'react-router';
import { useQuery } from '@tanstack/react-query';
import { Alert, Box, Breadcrumbs, Card, CardContent, Link, Skeleton, Stack, Typography } from '@mui/material';
import { adminData } from '../../api';
import { ApiError, errorMessage } from '../../api/errors';
import { useAuth, useSignedInAdmin } from '../../auth/AuthContext';
import { Field } from '../../components/Field';
import { PageHeader } from '../../components/PageHeader';
import { StatusChip } from '../../components/StatusChip';
import type { MatchSession } from '../../types/admin';
import { formatMatchTime, sideLabel } from '../../utils/format';
import { BookingsTable } from './BookingsTable';

/** ADM-050. The match session behind a booking: who holds Team A and Team B, and every booking made on it. */
export function MatchSessionPage() {
  const { bookingId = '' } = useParams();
  const { token } = useSignedInAdmin();
  const { handleApiError } = useAuth();
  const session = useQuery({
    queryKey: ['admin', 'booking', bookingId, 'session'],
    queryFn: () => adminData.matchSession(token, bookingId),
    retry: (n, e) => !(e instanceof ApiError && [403, 404, 422].includes(e.status)) && n < 2,
  });
  useEffect(() => {
    if (session.error) handleApiError(session.error);
  }, [session.error, handleApiError]);
  const s = session.data;
  const notFound = session.error instanceof ApiError && (session.error.status === 404 || session.error.status === 422);

  return (
    <>
      <Breadcrumbs sx={{ mb: 1 }}>
        <Link component={RouterLink} to="/bookings" underline="hover" color="inherit">
          Bookings
        </Link>
        <Link component={RouterLink} to={`/bookings/${bookingId}`} underline="hover" color="inherit">
          Booking
        </Link>
        <Typography color="text.primary">Match session</Typography>
      </Breadcrumbs>
      <PageHeader
        title="Match session and teams"
        screenId="ADM-050"
        description="A session is one match slot on one playing area. Team A and Team B can be booked separately, or one booking takes the full ground."
      />
      {notFound && <Alert severity="warning">This booking doesn't exist.</Alert>}
      {session.isError && !notFound && <Alert severity="error">{errorMessage(session.error)}</Alert>}
      {session.isPending && <Skeleton variant="rounded" height={200} />}
      {s && <SessionDetail s={s} />}
    </>
  );
}

function SessionDetail({ s }: { s: MatchSession }) {
  const fullGround = s.sides.every((x) => x.holder) && s.sides[0]!.holder!.bookingId === s.sides[1]!.holder!.bookingId;
  return (
    <Stack spacing={3}>
      <Card>
        <CardContent>
          <Box sx={{ display: 'grid', gap: 2, gridTemplateColumns: { xs: '1fr', sm: 'repeat(2, 1fr)', md: 'repeat(4, 1fr)' } }}>
            <Field label="When">{formatMatchTime(s.startsAt, s.endsAt)}</Field>
            <Field label="Ground">{[s.ground.name, s.area.name, s.ground.city].filter(Boolean).join(' · ') || '—'}</Field>
            <Field label="Format and ball">{s.format} · {s.ballType.toLowerCase()} ball</Field>
            <Field label="Resources allocated">
              {s.resources.allocated} of {s.resources.required}
              {!s.active && <StatusChip status="INACTIVE" label="Session inactive" />}
            </Field>
          </Box>
        </CardContent>
      </Card>

      <Box sx={{ display: 'grid', gap: 2, gridTemplateColumns: { xs: '1fr', md: '1fr 1fr' } }}>
        {s.sides.map(({ side, holder }) => (
          <Card key={side} variant="outlined" sx={{ borderColor: holder ? 'primary.main' : 'divider' }}>
            <CardContent>
              <Typography variant="h3">{sideLabel(side)}</Typography>
              {holder ? (
                <Stack spacing={0.5} sx={{ mt: 1 }}>
                  <Typography sx={{ fontWeight: 600 }}>{holder.teamName ?? 'Unnamed team'}</Typography>
                  <Typography color="text.secondary">Booked by {holder.customerName}</Typography>
                  <Stack direction="row" spacing={1} sx={{ alignItems: 'center' }}>
                    <StatusChip status={holder.status} />
                    <Link component={RouterLink} to={`/bookings/${holder.bookingId}`} underline="hover">
                      {fullGround ? 'Full-ground booking' : 'Open booking'}
                    </Link>
                  </Stack>
                </Stack>
              ) : (
                <Typography color="text.secondary" sx={{ mt: 1 }}>
                  Open — no active booking holds this side.
                </Typography>
              )}
            </CardContent>
          </Card>
        ))}
      </Box>

      <Card>
        <CardContent sx={{ pb: 0 }}>
          <Typography variant="h3">Every booking on this session</Typography>
          <Typography variant="body2" color="text.secondary">
            Includes cancelled and expired bookings, which released their side.
          </Typography>
        </CardContent>
        <BookingsTable rows={s.bookings} label="Bookings on this session" empty="No bookings." />
      </Card>
    </Stack>
  );
}
