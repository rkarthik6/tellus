import { useState } from 'react';
import { useForm } from 'react-hook-form';
import { zodResolver } from '@hookform/resolvers/zod';
import { z } from 'zod';
import { Navigate, useNavigate } from 'react-router';
import { Alert, Box, Button, Stack, TextField } from '@mui/material';
import { errorMessage, isUnauthenticated } from '../../api/errors';
import { AuthLayout } from '../../components/AuthLayout';
import { muiField } from '../../utils/form';
import { mfaCodeSchema } from '../../utils/validation';
import { useAuth } from '../AuthContext';

const schema = z.object({ code: mfaCodeSchema });

/** ADM-002. MFA is mandatory for every admin; no session exists until this succeeds. */
export function MfaPage() {
  const { pendingChallenge, completeMfa, cancelMfa } = useAuth();
  const navigate = useNavigate();
  const [error, setError] = useState<string | null>(null);
  const { register, handleSubmit, setValue, formState } = useForm<{ code: string }>({ resolver: zodResolver(schema), defaultValues: { code: '' } });

  if (!pendingChallenge) return <Navigate to="/login" replace />;

  const onSubmit = handleSubmit(async ({ code }) => {
    setError(null);
    try {
      // On success, RedirectIfSignedIn moves on to the page the admin originally asked for.
      await completeMfa(code);
    } catch (e) {
      if (isUnauthenticated(e)) {
        navigate('/login', { replace: true, state: { notice: errorMessage(e) } });
        return;
      }
      setError(errorMessage(e));
      setValue('code', '');
    }
  });

  return (
    <AuthLayout
      screenId="ADM-002"
      title="Verify it's you"
      subtitle={`Enter the 6-digit code from the authenticator app linked to ${pendingChallenge.maskedEmail}.`}
    >
      <Box component="form" noValidate onSubmit={onSubmit}>
        <Stack spacing={2.5}>
          {error && <Alert severity="error">{error}</Alert>}
          <TextField
            label="Authentication code"
            autoComplete="one-time-code"
            autoFocus
            {...muiField(register('code'))}
            error={!!formState.errors.code}
            helperText={formState.errors.code?.message}
            slotProps={{ htmlInput: { inputMode: 'numeric', maxLength: 6, pattern: '[0-9]*', style: { letterSpacing: '0.5em', fontSize: '1.25rem' } } }}
          />
          <Button type="submit" variant="contained" size="large" loading={formState.isSubmitting}>
            Verify and sign in
          </Button>
          <Button
            onClick={() => {
              cancelMfa();
              navigate('/login', { replace: true });
            }}
          >
            Use a different account
          </Button>
        </Stack>
      </Box>
    </AuthLayout>
  );
}
