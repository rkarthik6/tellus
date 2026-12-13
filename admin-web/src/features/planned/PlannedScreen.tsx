import { Alert, Card, CardContent, Chip, Stack, Typography } from '@mui/material';
import { PageHeader } from '../../components/PageHeader';
import { MODULES, type Screen } from '../../routes/screens';

const milestoneFor = (phase: number) => (phase <= 6 ? 1 : phase <= 10 ? 2 : 3);

/** Stands in for any registered screen that hasn't been built yet. Routing and access checks are already live. */
export function PlannedScreen({ screen }: { screen: Screen }) {
  return (
    <>
      <PageHeader title={screen.title} screenId={screen.id} />
      <Card sx={{ maxWidth: 720 }}>
        <CardContent>
          <Alert severity="info" sx={{ mb: 2 }}>
            This screen is planned for Phase {screen.phase} ({MODULES[screen.module].label}), Milestone {milestoneFor(screen.phase)}. It isn't built yet.
          </Alert>
          <Stack spacing={1.5}>
            <Typography variant="body2" color="text.secondary">
              Route <code>{screen.path}</code>
            </Typography>
            {screen.access.kind === 'permission' && (
              <Stack direction="row" spacing={1} sx={{ alignItems: 'center' }}>
                <Typography variant="body2" color="text.secondary">
                  Requires
                </Typography>
                <Chip label={screen.access.permission} size="small" variant="outlined" sx={{ fontFamily: 'monospace' }} />
              </Stack>
            )}
          </Stack>
        </CardContent>
      </Card>
    </>
  );
}
