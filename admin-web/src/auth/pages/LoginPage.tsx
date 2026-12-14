import { useState } from 'react';
import { useForm } from 'react-hook-form';
import { zodResolver } from '@hookform/resolvers/zod';
import { z } from 'zod';
import { Link as RouterLink, useLocation, useNavigate } from 'react-router';
import { Alert, Box, Button, Link, Stack, TextField, Typography } from '@mui/material';
import { IS_SIMULATED } from '../../api';
import { errorMessage } from '../../api/errors';
import { MOCK_ACCOUNTS, MOCK_MFA_CODE, MOCK_PASSWORD } from '../../api/mockAuthApi';
import { AuthLayout } from '../../components/AuthLayout';
import { PasswordField } from '../../components/PasswordField';
import { ROLE_LABELS } from '../../permissions/roles';
import { muiField } from '../../utils/form';
import { emailSchema } from '../../utils/validation';
import { useAuth, type SignOutReason } from '../AuthContext';

const schema = z.object({
  email: emailSchema,
  password: z.string().min(1, 'Enter your password.').max(128),
});
type Values = z.infer<typeof schema>;

const SIGN_OUT_MESSAGES: Partial<Record<SignOutReason, string>> = {
  idle: 'You were signed out after a period of inactivity.',
  expired: 'Your session has ended. Sign in again.',
  'password-changed': 'Your password was changed. Sign in with your new password.',
};

/** ADM-001. There is no public registration: admins are invited (ADM-102). */
export function LoginPage() {
  const { startLogin, lastSignOutReason } = useAuth();
  const navigate = useNavigate();
  const location = useLocation();
  const state = location.state as { from?: string; notice?: string } | null;
  const [error, setError] = useState<string | null>(null);
  const { register, handleSubmit, setValue, formState } = useForm<Values>({ resolver: zodResolver(schema), defaultValues: { email: '', password: '' } });

  const onSubmit = handleSubmit(async ({ email, password }) => {
    setError(null);
    try {
      // When the demo profile skips MFA, RedirectIfSignedIn moves on to the requested page.
      if ((await startLogin(email, password)) === 'mfa') navigate('/login/mfa', { state: { from: state?.from } });
    } catch (e) {
      setError(errorMessage(e));
      setValue('password', '');
    }
  });

  const notice = state?.notice ?? (lastSignOutReason ? SIGN_OUT_MESSAGES[lastSignOutReason] : undefined);

  return (
    <AuthLayout screenId="ADM-001" title="Sign in" subtitle="Use your Tellus staff account. You'll confirm with your authenticator app next.">
      <Box component="form" noValidate onSubmit={onSubmit}>
        <Stack spacing={2.5}>
          {notice && !error && <Alert severity="info">{notice}</Alert>}
          {error && <Alert severity="error">{error}</Alert>}
          <TextField
            label="Work email"
            type="email"
            autoComplete="username"
            autoFocus
            {...muiField(register('email'))}
            error={!!formState.errors.email}
            helperText={formState.errors.email?.message}
          />
          <PasswordField
            label="Password"
            autoComplete="current-password"
            {...muiField(register('password'))}
            error={!!formState.errors.password}
            helperText={formState.errors.password?.message}
          />
          <Button type="submit" variant="contained" size="large" loading={formState.isSubmitting}>
            Continue
          </Button>
          <Link component={RouterLink} to="/forgot-password" sx={{ alignSelf: 'center' }}>
            Forgot password?
          </Link>
        </Stack>
      </Box>
      {IS_SIMULATED && (
        <Alert severity="warning" variant="outlined" sx={{ mt: 3 }}>
          <Typography variant="body2" sx={{ fontWeight: 600 }}>
            Simulated accounts (local testing only)
          </Typography>
          <Typography variant="body2">
            Password <code>{MOCK_PASSWORD}</code> · MFA code <code>{MOCK_MFA_CODE}</code>
          </Typography>
          <Stack sx={{ mt: 1 }}>
            {MOCK_ACCOUNTS.map((a) => (
              <Link
                key={a.email}
                component="button"
                type="button"
                variant="body2"
                sx={{ textAlign: 'left' }}
                onClick={() => {
                  setValue('email', a.email, { shouldValidate: true });
                  setValue('password', MOCK_PASSWORD, { shouldValidate: true });
                }}
              >
                {a.email} — {a.roles.map((r) => ROLE_LABELS[r]).join(', ')}
              </Link>
            ))}
          </Stack>
        </Alert>
      )}
    </AuthLayout>
  );
}
