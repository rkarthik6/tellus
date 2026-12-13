import { useMemo } from 'react';
import { Link as RouterLink } from 'react-router';
import { Box, Card, CardActionArea, CardContent, LinearProgress, Stack, Typography } from '@mui/material';
import { useSignedInAdmin } from '../../auth/AuthContext';
import { PageHeader } from '../../components/PageHeader';
import { navigationFor } from '../../layouts/navigation';
import { ROLE_LABELS } from '../../permissions/roles';
import { MODULES, SCREENS, type ModuleKey } from '../../routes/screens';

const moduleOrder = Object.keys(MODULES) as ModuleKey[];

/** Landing page until the Phase 2 dashboard (ADM-009) is built. */
export function HomePage() {
  const { admin } = useSignedInAdmin();
  const groups = useMemo(() => navigationFor(admin.permissions), [admin.permissions]);
  const progress = useMemo(
    () =>
      moduleOrder.map((m) => {
        const screens = SCREENS.filter((s) => s.module === m);
        return { module: m, ...MODULES[m], built: screens.filter((s) => s.built).length, total: screens.length };
      }),
    [],
  );
  const built = SCREENS.filter((s) => s.built).length;

  return (
    <>
      <PageHeader
        title={`Welcome, ${admin.displayName.split(' ')[0]}`}
        description={`Signed in as ${admin.roles.map((r) => ROLE_LABELS[r]).join(', ')}. The menu shows only the areas your role can open.`}
      />

      <Typography variant="h2" sx={{ mb: 2 }}>
        Your areas
      </Typography>
      <Box sx={{ display: 'grid', gap: 2, gridTemplateColumns: { xs: '1fr', sm: 'repeat(2, 1fr)', lg: 'repeat(4, 1fr)' }, mb: 5 }}>
        {groups.map((g) => (
          <Card key={g.module}>
            <CardActionArea component={RouterLink} to={g.items[0]!.path} sx={{ height: '100%' }}>
              <CardContent>
                <Typography variant="h3">{g.label}</Typography>
                <Typography variant="body2" color="text.secondary">
                  {g.items.length} screen{g.items.length === 1 ? '' : 's'}
                </Typography>
              </CardContent>
            </CardActionArea>
          </Card>
        ))}
      </Box>

      <Typography variant="h2" sx={{ mb: 0.5 }}>
        Build progress
      </Typography>
      <Typography color="text.secondary" sx={{ mb: 2 }}>
        {built} of {SCREENS.length} screens built. Unbuilt screens open a placeholder with their screen ID.
      </Typography>
      <Card sx={{ maxWidth: 880 }}>
        <CardContent>
          <Stack spacing={1.5}>
            {progress.map((p) => (
              <Stack key={p.module} direction="row" spacing={2} sx={{ alignItems: 'center' }}>
                <Typography variant="body2" sx={{ width: 150, flexShrink: 0 }}>
                  {p.phase}. {p.label}
                </Typography>
                <LinearProgress variant="determinate" value={(p.built / p.total) * 100} sx={{ flex: 1, height: 8, borderRadius: 4 }} aria-label={`${p.label}: ${p.built} of ${p.total} built`} />
                <Typography variant="body2" color="text.secondary" sx={{ width: 48, textAlign: 'right', fontVariantNumeric: 'tabular-nums' }}>
                  {p.built}/{p.total}
                </Typography>
              </Stack>
            ))}
          </Stack>
        </CardContent>
      </Card>
    </>
  );
}
