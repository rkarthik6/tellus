import { useForm, useWatch } from 'react-hook-form';
import { zodResolver } from '@hookform/resolvers/zod';
import { z } from 'zod';
import { useMutation } from '@tanstack/react-query';
import { Alert, Box, Button, Card, CardContent, Stack } from '@mui/material';
import { authApi } from '../../api';
import { errorMessage } from '../../api/errors';
import { useAuth, useSignedInAdmin } from '../../auth/AuthContext';
import { PageHeader } from '../../components/PageHeader';
import { PasswordField } from '../../components/PasswordField';
import { PasswordRules } from '../../components/PasswordRules';
import { muiField } from '../../utils/form';
import { newPasswordSchema } from '../../utils/validation';

const schema = z
  .object({ current: z.string().min(1, 'Enter your current password.'), next: newPasswordSchema, confirm: z.string() })
  .refine((v) => v.next === v.confirm, { path: ['confirm'], message: 'Passwords do not match.' })
  .refine((v) => v.next !== v.current, { path: ['next'], message: 'Choose a password different from your current one.' });
type Values = z.infer<typeof schema>;

/** ADM-006. Changing the password signs out every other session. */
export function ChangePasswordPage() {
  const { token, admin } = useSignedInAdmin();
  const { handleApiError, setAdmin } = useAuth();
  const { register, handleSubmit, control, formState, reset } = useForm<Values>({ resolver: zodResolver(schema), defaultValues: { current: '', next: '', confirm: '' } });
  const next = useWatch({ control, name: 'next' });

  const change = useMutation({
    mutationFn: (v: Values) => authApi.changePassword(token, v.current, v.next),
    onSuccess: () => {
      reset();
      setAdmin({ ...admin, passwordChangedAt: new Date().toISOString() });
    },
    onError: handleApiError,
  });

  return (
    <>
      <PageHeader title="Change password" screenId="ADM-006" description="Your other sessions are signed out when the password changes. This session stays signed in." />
      <Card sx={{ maxWidth: 560 }}>
        <CardContent>
          <Box component="form" noValidate onSubmit={handleSubmit((v) => change.mutate(v))}>
            <Stack spacing={2.5}>
              {change.isError && <Alert severity="error">{errorMessage(change.error)}</Alert>}
              {change.isSuccess && <Alert severity="success">Password changed. Your other sessions were signed out.</Alert>}
              <PasswordField label="Current password" autoComplete="current-password" {...muiField(register('current'))} error={!!formState.errors.current} helperText={formState.errors.current?.message} />
              <PasswordField label="New password" autoComplete="new-password" {...muiField(register('next'))} error={!!formState.errors.next} helperText={formState.errors.next?.message} />
              <PasswordRules value={next} />
              <PasswordField label="Confirm new password" autoComplete="new-password" {...muiField(register('confirm'))} error={!!formState.errors.confirm} helperText={formState.errors.confirm?.message} />
              <Box>
                <Button type="submit" variant="contained" loading={change.isPending}>
                  Change password
                </Button>
              </Box>
            </Stack>
          </Box>
        </CardContent>
      </Card>
    </>
  );
}
