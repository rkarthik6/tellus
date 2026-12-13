import { Link as RouterLink, useLocation } from 'react-router';
import { Box, Button, Stack, Typography } from '@mui/material';
import LockOutlined from '@mui/icons-material/LockOutlined';
import { useAuth } from '../../auth/AuthContext';
import { ROLE_LABELS } from '../../permissions/roles';

/** ADM-008. Shown when a signed-in admin opens a screen their roles don't cover. */
export function UnauthorizedPage() {
  const { admin } = useAuth();
  const state = useLocation().state as { from?: string; permission?: string } | null;
  return (
    <Box sx={{ maxWidth: 560, mx: 'auto', textAlign: 'center', py: { xs: 4, md: 8 } }}>
      <LockOutlined sx={{ fontSize: 56, color: 'text.secondary' }} />
      <Typography variant="h1" sx={{ mt: 2 }}>
        You don't have access to this page
      </Typography>
      <Typography color="text.secondary" sx={{ mt: 1.5 }}>
        Signed in as {admin?.roles.map((r) => ROLE_LABELS[r]).join(', ')}. This page needs{' '}
        {state?.permission ? <>the <code>{state.permission}</code> permission</> : 'a permission'}, which your role doesn't include. If you need it for your work, ask a Super
        Admin to review your role.
      </Typography>
      <Typography variant="caption" color="text.secondary" sx={{ display: 'block', mt: 2 }}>
        ADM-008 · This attempt has been recorded.
      </Typography>
      <Stack direction="row" spacing={1.5} sx={{ justifyContent: 'center', mt: 4 }}>
        <Button component={RouterLink} to="/" variant="contained">
          Go to home
        </Button>
      </Stack>
    </Box>
  );
}
