import { useEffect, useState } from 'react';
import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query';
import {
  Alert,
  Button,
  Card,
  Chip,
  Dialog,
  DialogActions,
  DialogContent,
  DialogContentText,
  DialogTitle,
  List,
  ListItem,
  ListItemIcon,
  ListItemText,
  Skeleton,
  Stack,
  Typography,
} from '@mui/material';
import Computer from '@mui/icons-material/Computer';
import PhoneAndroid from '@mui/icons-material/PhoneAndroid';
import { authApi } from '../../api';
import { errorMessage } from '../../api/errors';
import { useAuth, useSignedInAdmin } from '../../auth/AuthContext';
import { PageHeader } from '../../components/PageHeader';
import type { AdminSession } from '../../types/auth';
import { formatDateTime, formatRelative } from '../../utils/format';

type Pending = { kind: 'one'; session: AdminSession } | { kind: 'others' } | null;

/** ADM-007. An admin's own sessions. Security Admins see everyone's in ADM-106. */
export function SessionsPage() {
  const { token } = useSignedInAdmin();
  const { handleApiError } = useAuth();
  const queryClient = useQueryClient();
  const [pending, setPending] = useState<Pending>(null);
  const [notice, setNotice] = useState<string | null>(null);

  const sessions = useQuery({ queryKey: ['account', 'sessions'], queryFn: () => authApi.listSessions(token) });
  useEffect(() => {
    if (sessions.error) handleApiError(sessions.error);
  }, [sessions.error, handleApiError]);

  const revoke = useMutation({
    mutationFn: async (p: NonNullable<Pending>) => (p.kind === 'one' ? authApi.revokeSession(token, p.session.id).then(() => 1) : authApi.revokeOtherSessions(token)),
    onSuccess: (count) => {
      setNotice(count === 1 ? 'Session signed out.' : `${count} sessions signed out.`);
      void queryClient.invalidateQueries({ queryKey: ['account', 'sessions'] });
    },
    onError: handleApiError,
    onSettled: () => setPending(null),
  });

  const others = sessions.data?.filter((s) => !s.current).length ?? 0;

  return (
    <>
      <PageHeader
        title="Active sessions"
        screenId="ADM-007"
        description="Devices currently signed in to your admin account. Sign out any session you don't recognise and change your password."
        actions={
          <Button variant="outlined" color="error" disabled={others === 0} onClick={() => setPending({ kind: 'others' })}>
            Sign out all other sessions
          </Button>
        }
      />
      <Stack spacing={2} sx={{ maxWidth: 880 }}>
        {notice && (
          <Alert severity="success" onClose={() => setNotice(null)}>
            {notice}
          </Alert>
        )}
        {revoke.isError && <Alert severity="error">{errorMessage(revoke.error)}</Alert>}
        {sessions.isError && <Alert severity="error">{errorMessage(sessions.error)}</Alert>}
        <Card>
          {sessions.isPending ? (
            <Stack spacing={1} sx={{ p: 2 }}>
              <Skeleton height={56} />
              <Skeleton height={56} />
            </Stack>
          ) : (
            <List disablePadding>
              {sessions.data?.map((s, i) => (
                <ListItem
                  key={s.id}
                  divider={i < sessions.data.length - 1}
                  sx={{ py: 2, alignItems: 'flex-start' }}
                  secondaryAction={
                    s.current ? undefined : (
                      <Button color="error" size="small" onClick={() => setPending({ kind: 'one', session: s })}>
                        Sign out
                      </Button>
                    )
                  }
                >
                  <ListItemIcon sx={{ mt: 0.5 }}>{/Android|iOS/.test(s.browser) ? <PhoneAndroid /> : <Computer />}</ListItemIcon>
                  <ListItemText
                    primary={
                      <Stack direction="row" spacing={1} sx={{ alignItems: 'center' }}>
                        <Typography sx={{ fontWeight: 600 }}>{s.browser}</Typography>
                        {s.current && <Chip label="This session" size="small" color="success" />}
                      </Stack>
                    }
                    secondary={
                      <>
                        {s.ipAddress}
                        {s.location ? ` · ${s.location}` : ''} · Active {formatRelative(s.lastActiveAt)}
                        <br />
                        Signed in {formatDateTime(s.createdAt)} · Expires {formatDateTime(s.expiresAt)}
                      </>
                    }
                    sx={{ pr: s.current ? 0 : 10 }}
                  />
                </ListItem>
              ))}
            </List>
          )}
        </Card>
      </Stack>

      <Dialog open={pending !== null} onClose={() => !revoke.isPending && setPending(null)}>
        <DialogTitle>{pending?.kind === 'others' ? 'Sign out all other sessions?' : 'Sign out this session?'}</DialogTitle>
        <DialogContent>
          <DialogContentText>
            {pending?.kind === 'others'
              ? `${others} other session${others === 1 ? '' : 's'} will be signed out immediately. You stay signed in here.`
              : pending?.kind === 'one'
                ? `${pending.session.browser} (${pending.session.ipAddress}) will be signed out immediately.`
                : null}
          </DialogContentText>
        </DialogContent>
        <DialogActions>
          <Button onClick={() => setPending(null)} disabled={revoke.isPending}>
            Cancel
          </Button>
          <Button color="error" variant="contained" loading={revoke.isPending} onClick={() => pending && revoke.mutate(pending)}>
            Sign out
          </Button>
        </DialogActions>
      </Dialog>
    </>
  );
}
