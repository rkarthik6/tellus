import { useState } from 'react';
import { useForm, useWatch } from 'react-hook-form';
import { zodResolver } from '@hookform/resolvers/zod';
import { z } from 'zod';
import { Link as RouterLink, useNavigate, useSearchParams } from 'react-router';
import { Alert, Box, Button, Stack } from '@mui/material';
import { authApi } from '../../api';
import { errorMessage } from '../../api/errors';
import { AuthLayout } from '../../components/AuthLayout';
import { PasswordField } from '../../components/PasswordField';
import { PasswordRules } from '../../components/PasswordRules';
import { muiField } from '../../utils/form';
import { newPasswordSchema } from '../../utils/validation';

const schema = z
  .object({ password: newPasswordSchema, confirm: z.string() })
  .refine((v) => v.password === v.confirm, { path: ['confirm'], message: 'Passwords do not match.' });
type Values = z.infer<typeof schema>;

/** ADM-004. Reached from the emailed link. Resetting signs the admin out everywhere. */
export function ResetPasswordPage() {
  const [params] = useSearchParams();
  // `oobCode` is the parameter name in Firebase password-reset links.
  const token = params.get('token') ?? params.get('oobCode') ?? '';
  const navigate = useNavigate();
  const [error, setError] = useState<string | null>(null);
  const { register, handleSubmit, control, formState } = useForm<Values>({ resolver: zodResolver(schema), defaultValues: { password: '', confirm: '' } });
  const password = useWatch({ control, name: 'password' });

  if (!/^[A-Za-z0-9_-]{16,256}$/.test(token)) {
    return (
      <AuthLayout screenId="ADM-004" title="Link not valid">
        <Stack spacing={2.5}>
          <Alert severity="error">This reset link is incomplete or invalid. Request a new one.</Alert>
          <Button component={RouterLink} to="/forgot-password" variant="contained">
            Request a new link
          </Button>
        </Stack>
      </AuthLayout>
    );
  }

  const onSubmit = handleSubmit(async ({ password }) => {
    setError(null);
    try {
      await authApi.resetPassword(token, password);
      navigate('/login', { replace: true, state: { notice: 'Password updated. All your sessions were signed out. Sign in with your new password.' } });
    } catch (e) {
      setError(errorMessage(e));
    }
  });

  return (
    <AuthLayout screenId="ADM-004" title="Choose a new password" subtitle="This signs you out of every device.">
      <Box component="form" noValidate onSubmit={onSubmit}>
        <Stack spacing={2.5}>
          {error && <Alert severity="error">{error}</Alert>}
          <PasswordField
            label="New password"
            autoComplete="new-password"
            autoFocus
            {...muiField(register('password'))}
            error={!!formState.errors.password}
            helperText={formState.errors.password?.message}
          />
          <PasswordRules value={password} />
          <PasswordField
            label="Confirm new password"
            autoComplete="new-password"
            {...muiField(register('confirm'))}
            error={!!formState.errors.confirm}
            helperText={formState.errors.confirm?.message}
          />
          <Button type="submit" variant="contained" size="large" loading={formState.isSubmitting}>
            Update password
          </Button>
        </Stack>
      </Box>
    </AuthLayout>
  );
}
