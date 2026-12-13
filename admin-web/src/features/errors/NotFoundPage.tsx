import { Link as RouterLink } from 'react-router';
import { Box, Button, Typography } from '@mui/material';

export function NotFoundPage() {
  return (
    <Box sx={{ maxWidth: 560, mx: 'auto', textAlign: 'center', py: 8 }}>
      <Typography variant="h1">Page not found</Typography>
      <Typography color="text.secondary" sx={{ mt: 1.5 }}>
        Check the address, or use the menu to find what you need.
      </Typography>
      <Button component={RouterLink} to="/" variant="contained" sx={{ mt: 4 }}>
        Go to home
      </Button>
    </Box>
  );
}
