import { Alert } from '@mui/material';
import { IS_SIMULATED } from '../api';

/** Always visible in simulated mode so nobody mistakes sample data for real records. */
export function SimulatedBanner() {
  if (!IS_SIMULATED) return null;
  return (
    <Alert
      severity="warning"
      variant="filled"
      icon={false}
      sx={{ borderRadius: 0, py: 0, justifyContent: 'center', textAlign: 'center', '& .MuiAlert-message': { py: 0.5 } }}
    >
      Development build · simulated data · no real accounts, bookings or payments
    </Alert>
  );
}
