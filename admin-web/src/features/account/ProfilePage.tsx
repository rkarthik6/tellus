import { useForm } from 'react-hook-form';
import { zodResolver } from '@hookform/resolvers/zod';
import { z } from 'zod';
import { useMutation } from '@tanstack/react-query';
import { Link as RouterLink } from 'react-router';
import { Alert, Avatar, Box, Button, Card, CardContent, Chip, Divider, Stack, TextField, Typography } from '@mui/material';
import { authApi } from '../../api';
import { errorMessage } from '../../api/errors';
import { useAuth, useSignedInAdmin } from '../../auth/AuthContext';
import { PageHeader } from '../../components/PageHeader';
import { ROLE_LABELS } from '../../permissions/roles';
import { formatDateTime, initials } from '../../utils/format';
import { muiField } from '../../utils/form';
import { indianPhoneSchema } from '../../utils/validation';

const schema = z.object({
  displayName: z
    .string()
    .trim()
    .min(2, 'Enter at least 2 characters.')
    .max(80, 'Use 80 characters or fewer.')
    .refine((v) => !/[\u0000-\u001f<>]/.test(v), 'Name contains characters that are not allowed.'),
  phone: indianPhoneSchema,
});
type Values = z.infer<typeof schema>;

function Field({ label, children }: { label: string; children: React.ReactNode }) {
  return (
    <Stack direction={{ xs: 'column', sm: 'row' }} spacing={{ xs: 0.5, sm: 2 }} sx={{ py: 1.25 }}>
      <Typography color="text.secondary" sx={{ width: { sm: 200 }, flexShrink: 0 }}>
        {label}
      </Typography>
      <Box sx={{ minWidth: 0 }}>{children}</Box>
    </Stack>
  );
}

/** ADM-005. Roles and permissions are read-only here; Super Admins change them in ADM-099. */
export function ProfilePage() {
  const { admin, token } = useSignedInAdmin();
  const { setAdmin, handleApiError } = useAuth();
  const { register, handleSubmit, formState, reset } = useForm<Values>({
    resolver: zodResolver(schema),
    defaultValues: { displayName: admin.displayName, phone: admin.phone ?? '' },
  });

  const save = useMutation({
    mutationFn: (v: Values) => authApi.updateProfile(token, { displayName: v.displayName, phone: v.phone || null }),
    onSuccess: (updated) => {
      setAdmin(updated);
      reset({ displayName: updated.displayName, phone: updated.phone ?? '' });
    },
    onError: handleApiError,
  });

  return (
    <>
      <PageHeader title="My profile" screenId="ADM-005" />
      <Stack spacing={3} sx={{ maxWidth: 880 }}>
        <Card>
          <CardContent>
            <Stack direction="row" spacing={2} sx={{ alignItems: 'center', mb: 2 }}>
              <Avatar sx={{ width: 56, height: 56, bgcolor: 'primary.main' }}>{initials(admin.displayName)}</Avatar>
              <Box>
                <Typography variant="h3">{admin.displayName}</Typography>
                <Typography color="text.secondary">{admin.email}</Typography>
              </Box>
            </Stack>
            <Divider />
            <Field label="Roles">
              <Stack direction="row" spacing={1} sx={{ flexWrap: 'wrap', gap: 1 }}>
                {admin.roles.map((r) => (
                  <Chip key={r} label={ROLE_LABELS[r]} color="primary" size="small" />
                ))}
              </Stack>
            </Field>
            <Field label="Two-factor authentication">
              <Chip label={admin.mfaEnabled ? 'Enabled · authenticator app' : 'Not set up'} color={admin.mfaEnabled ? 'success' : 'error'} size="small" variant="outlined" />
            </Field>
            <Field label="Last sign-in">{formatDateTime(admin.lastLoginAt)}</Field>
            <Field label="Password last changed">
              {formatDateTime(admin.passwordChangedAt)}{' '}
              <Button component={RouterLink} to="/account/password" size="small">
                Change
              </Button>
            </Field>
            <Field label="Permissions">
              <Typography variant="body2" color="text.secondary">
                {admin.permissions.length} granted by your roles
              </Typography>
              <Stack direction="row" sx={{ flexWrap: 'wrap', gap: 0.75, mt: 1 }}>
                {admin.permissions.map((p) => (
                  <Chip key={p} label={p} size="small" variant="outlined" sx={{ fontFamily: 'monospace', fontSize: '0.75rem' }} />
                ))}
              </Stack>
            </Field>
          </CardContent>
        </Card>

        <Card>
          <CardContent>
            <Typography variant="h3" sx={{ mb: 2 }}>
              Contact details
            </Typography>
            <Box component="form" noValidate onSubmit={handleSubmit((v) => save.mutate(v))}>
              <Stack spacing={2.5} sx={{ maxWidth: 480 }}>
                {save.isError && <Alert severity="error">{errorMessage(save.error)}</Alert>}
                {save.isSuccess && !formState.isDirty && <Alert severity="success">Profile updated.</Alert>}
                <TextField label="Display name" {...muiField(register('displayName'))} error={!!formState.errors.displayName} helperText={formState.errors.displayName?.message} />
                <TextField label="Email" value={admin.email} disabled helperText="Your sign-in email can only be changed by a Super Admin." />
                <TextField
                  label="Mobile number (optional)"
                  placeholder="+919876543210"
                  autoComplete="tel"
                  {...muiField(register('phone'))}
                  error={!!formState.errors.phone}
                  helperText={formState.errors.phone?.message ?? 'Used only for urgent security notices.'}
                />
                <Box>
                  <Button type="submit" variant="contained" loading={save.isPending} disabled={!formState.isDirty}>
                    Save changes
                  </Button>
                </Box>
              </Stack>
            </Box>
          </CardContent>
        </Card>
      </Stack>
    </>
  );
}
