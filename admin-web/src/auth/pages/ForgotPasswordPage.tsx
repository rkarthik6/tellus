import { useEffect, useState } from 'react';
import { useForm } from 'react-hook-form';
import { zodResolver } from '@hookform/resolvers/zod';
import { z } from 'zod';
import { Link as RouterLink } from 'react-router';
import { Alert, Box, Button, Link, Stack, TextField } from '@mui/material';
import { IS_SIMULATED, authApi, onSimulatedResetEmail } from '../../api';
import { errorMessage } from '../../api/errors';
import { AuthLayout } from '../../components/AuthLayout';
import { muiField } from '../../utils/form';
import { emailSchema } from '../../utils/validation';

const schema = z.object({ email: emailSchema });

/** ADM-003. The response is identical whether or not the email belongs to an admin. */
export function ForgotPasswordPage() {
  const [sent, setSent] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [simulatedLink, setSimulatedLink] = useState<string | null>(null);
  const { register, handleSubmit, formState } = useForm<{ email: string }>({ resolver: zodResolver(schema), defaultValues: { email: '' } });

  useEffect(() => (IS_SIMULATED ? onSimulatedResetEmail((_email, link) => setSimulatedLink(link)) : undefined), []);

  const onSubmit = handleSubmit(async ({ email }) => {
    setError(null);
    try {
      await authApi.forgotPassword(email);
      setSent(true);
    } catch (e) {
      setError(errorMessage(e));
    }
  });

  return (
    <AuthLayout screenId="ADM-003" title="Reset your password" subtitle="We'll email a reset link to your work address. The link works once and expires in 30 minutes.">
      {sent ? (
        <Stack spacing={2.5}>
          <Alert severity="success">If that email belongs to a pitchGo admin account, a reset link is on its way. Check your inbox.</Alert>
          {simulatedLink && (
            <Alert severity="warning" variant="outlined">
              Simulated email: <Link component={RouterLink} to={simulatedLink}>open the reset link</Link>
            </Alert>
          )}
          <Button component={RouterLink} to="/login" variant="outlined">
            Back to sign in
          </Button>
        </Stack>
      ) : (
        <Box component="form" noValidate onSubmit={onSubmit}>
          <Stack spacing={2.5}>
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
            <Button type="submit" variant="contained" size="large" loading={formState.isSubmitting}>
              Send reset link
            </Button>
            <Link component={RouterLink} to="/login" sx={{ alignSelf: 'center' }}>
              Back to sign in
            </Link>
          </Stack>
        </Box>
      )}
    </AuthLayout>
  );
}
