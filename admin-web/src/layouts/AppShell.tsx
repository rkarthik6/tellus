import { useLayoutEffect, useMemo, useRef, useState } from 'react';
import { useAppName } from '../hooks/useAppName';
import { Link as RouterLink, Outlet, useLocation, useNavigate } from 'react-router';
import {
  AppBar,
  Avatar,
  Box,
  Button,
  Chip,
  Collapse,
  Dialog,
  DialogActions,
  DialogContent,
  DialogContentText,
  DialogTitle,
  Divider,
  Drawer,
  IconButton,
  List,
  ListItemButton,
  ListItemIcon,
  ListItemText,
  ListSubheader,
  Menu,
  MenuItem,
  Stack,
  Toolbar,
  Typography,
  useMediaQuery,
  useTheme,
} from '@mui/material';
import AccountBalance from '@mui/icons-material/AccountBalance';
import Assessment from '@mui/icons-material/Assessment';
import Campaign from '@mui/icons-material/Campaign';
import Dashboard from '@mui/icons-material/Dashboard';
import EventNote from '@mui/icons-material/EventNote';
import ExpandLess from '@mui/icons-material/ExpandLess';
import ExpandMore from '@mui/icons-material/ExpandMore';
import Home from '@mui/icons-material/Home';
import Logout from '@mui/icons-material/Logout';
import ManageAccounts from '@mui/icons-material/ManageAccounts';
import MenuIcon from '@mui/icons-material/Menu';
import People from '@mui/icons-material/People';
import Security from '@mui/icons-material/Security';
import Settings from '@mui/icons-material/Settings';
import Stadium from '@mui/icons-material/Stadium';
import Storage from '@mui/icons-material/Storage';
import SupportAgent from '@mui/icons-material/SupportAgent';
import Badge from '@mui/icons-material/Badge';
import { IS_SIMULATED } from '../api';
import { useAuth, useSignedInAdmin } from '../auth/AuthContext';
import { SimulatedBanner } from '../components/SimulatedBanner';
import { useIdleTimeout } from '../hooks/useIdleTimeout';
import { ROLE_LABELS } from '../permissions/roles';
import type { ModuleKey } from '../routes/screens';
import { SIDEBAR_WIDTH } from '../theme/theme';
import { ColorThemeMenu } from '../theme/ColorThemeMenu';
import { initials } from '../utils/format';
import { navigationFor } from './navigation';

const MODULE_ICONS: Record<ModuleKey, React.ReactNode> = {
  auth: <ManageAccounts />,
  dashboard: <Dashboard />,
  users: <People />,
  owners: <Badge />,
  grounds: <Stadium />,
  bookings: <EventNote />,
  finance: <AccountBalance />,
  masters: <Storage />,
  marketing: <Campaign />,
  support: <SupportAgent />,
  reports: <Assessment />,
  security: <Security />,
  settings: <Settings />,
};

const IDLE_MINUTES = Math.max(1, Number(import.meta.env.VITE_IDLE_TIMEOUT_MINUTES ?? 15) || 15);

function Sidebar({ onNavigate }: { onNavigate: () => void }) {
  const { admin } = useSignedInAdmin();
  const { pathname } = useLocation();
  const reduceMotion = useMediaQuery('(prefers-reduced-motion: reduce)');
  const groups = useMemo(() => navigationFor(admin.permissions), [admin.permissions]);
  const activeModule = groups.find((g) => g.items.some((i) => pathname === i.path || pathname.startsWith(i.path + '/')))?.module;
  const [open, setOpen] = useState<Set<ModuleKey>>(() => new Set(activeModule ? [activeModule] : []));
  const toggle = (m: ModuleKey) => setOpen((prev) => (prev.has(m) ? new Set([...prev].filter((x) => x !== m)) : new Set([...prev, m])));

  return (
    <Box component="nav" aria-label="Main" sx={{ overflowY: 'auto', overscrollBehaviorY: 'contain', minHeight: 0, flex: 1 }}>
      <List dense>
        <ListItemButton component={RouterLink} to="/" selected={pathname === '/'} onClick={onNavigate}>
          <ListItemIcon>
            <Home />
          </ListItemIcon>
          <ListItemText primary="Home" />
        </ListItemButton>
      </List>
      <List dense subheader={<ListSubheader disableSticky>Administration</ListSubheader>}>
        {groups.map((g) => {
          const expanded = open.has(g.module);
          return (
            <Box key={g.module}>
              <ListItemButton onClick={() => toggle(g.module)} aria-expanded={expanded}>
                <ListItemIcon>{MODULE_ICONS[g.module]}</ListItemIcon>
                <ListItemText primary={g.label} />
                {expanded ? <ExpandLess fontSize="small" /> : <ExpandMore fontSize="small" />}
              </ListItemButton>
              <Collapse in={expanded} timeout={reduceMotion ? 0 : 'auto'} unmountOnExit>
                <List dense disablePadding>
                  {g.items.map((item) => (
                    <ListItemButton key={item.id} component={RouterLink} to={item.path} selected={pathname === item.path} onClick={onNavigate} sx={{ pl: 7 }}>
                      <ListItemText
                        primary={item.title}
                        slotProps={{ primary: { variant: 'body2', color: item.built ? 'text.primary' : 'text.secondary' } }}
                      />
                    </ListItemButton>
                  ))}
                </List>
              </Collapse>
            </Box>
          );
        })}
      </List>
      <Divider />
      <List dense subheader={<ListSubheader disableSticky>My account</ListSubheader>}>
        {[
          { to: '/account/profile', label: 'Profile' },
          { to: '/account/password', label: 'Change password' },
          { to: '/account/sessions', label: 'Active sessions' },
        ].map((l) => (
          <ListItemButton key={l.to} component={RouterLink} to={l.to} selected={pathname === l.to} onClick={onNavigate} sx={{ pl: 2 }}>
            <ListItemText primary={l.label} />
          </ListItemButton>
        ))}
      </List>
    </Box>
  );
}

/** Signed-in layout: header, permission-filtered sidebar, idle sign-out. */
export function AppShell() {
  const theme = useTheme();
  const desktop = useMediaQuery(theme.breakpoints.up('lg'));
  const reduceMotion = useMediaQuery('(prefers-reduced-motion: reduce)');
  const { pathname } = useLocation();
  const main = useRef<HTMLElement>(null);

  useLayoutEffect(() => {
    if (main.current) main.current.scrollTop = 0;
  }, [pathname]);
  const [mobileOpen, setMobileOpen] = useState(false);
  const [menuAnchor, setMenuAnchor] = useState<HTMLElement | null>(null);
  const { admin } = useSignedInAdmin();
  const { signOut } = useAuth();
  const navigate = useNavigate();

  const idle = useIdleTimeout({
    timeoutMs: IDLE_MINUTES * 60_000,
    warnMs: 60_000,
    onTimeout: () => {
      void signOut('idle');
      navigate('/login', { replace: true });
    },
  });

  const handleSignOut = () => {
    setMenuAnchor(null);
    void signOut('manual');
    navigate('/login', { replace: true });
  };

  const appName = useAppName();
  const drawerContent = (
    <Stack sx={{ height: '100%' }}>
      <Toolbar sx={{ gap: 1.5 }}>
        <Box component="img" src="/favicon.svg" alt="" sx={{ width: 32, height: 32 }} />
        <Box>
          <Typography sx={{ fontWeight: 800, color: 'primary.main', lineHeight: 1.1 }}>{appName}</Typography>
          <Typography variant="caption" color="text.secondary">
            Admin portal
          </Typography>
        </Box>
      </Toolbar>
      <Divider />
      <Sidebar onNavigate={() => setMobileOpen(false)} />
    </Stack>
  );

  return (
    <Box sx={{ display: 'flex', flexDirection: 'column', height: '100dvh', overflow: 'hidden' }}>
      <a href="#main" className="skip-link">
        Skip to content
      </a>
      <SimulatedBanner />
      <Box sx={{ display: 'flex', flex: 1, minHeight: 0 }}>
        <Drawer
          variant={desktop ? 'permanent' : 'temporary'}
          open={desktop || mobileOpen}
          onClose={() => setMobileOpen(false)}
          ModalProps={{ keepMounted: true }}
          transitionDuration={reduceMotion ? 0 : undefined}
          slotProps={{ paper: { className: 'admin-sidebar' } }}
          sx={{
            width: desktop ? SIDEBAR_WIDTH : undefined,
            flexShrink: 0,
            '& .MuiDrawer-paper': { width: SIDEBAR_WIDTH, boxSizing: 'border-box', position: desktop ? 'relative' : 'fixed', height: '100%', maxWidth: '100%' },
          }}
        >
          {drawerContent}
        </Drawer>

        <Box sx={{ flex: 1, minWidth: 0, minHeight: 0, display: 'flex', flexDirection: 'column' }}>
          <AppBar className="admin-header" position="static" color="inherit" elevation={0} sx={{ flexShrink: 0, bgcolor: 'background.paper', borderBottom: 1, borderColor: 'divider' }}>
            <Toolbar sx={{ gap: 1 }}>
              {!desktop && (
                <IconButton edge="start" aria-label="Open menu" onClick={() => setMobileOpen(true)}>
                  <MenuIcon />
                </IconButton>
              )}
              <Box sx={{ flex: 1 }} />
              <ColorThemeMenu />
              {IS_SIMULATED && <Chip label="Simulated" color="warning" size="small" variant="outlined" sx={{ display: { xs: 'none', sm: 'inline-flex' } }} />}
              <Button
                onClick={(e) => setMenuAnchor(e.currentTarget)}
                aria-haspopup="menu"
                aria-label="Account menu"
                color="inherit"
                sx={{ gap: 1, pl: 1, pr: 1 }}
                endIcon={<ExpandMore />}
              >
                <Avatar sx={{ width: 32, height: 32, bgcolor: 'primary.main', fontSize: '0.875rem' }}>{initials(admin.displayName)}</Avatar>
                <Box sx={{ textAlign: 'left', display: { xs: 'none', sm: 'block' } }}>
                  <Typography variant="body2" sx={{ fontWeight: 600, lineHeight: 1.2 }}>
                    {admin.displayName}
                  </Typography>
                  <Typography variant="caption" color="text.secondary">
                    {admin.roles.map((r) => ROLE_LABELS[r]).join(', ')}
                  </Typography>
                </Box>
              </Button>
              <Menu transitionDuration={reduceMotion ? 0 : 'auto'} anchorEl={menuAnchor} open={!!menuAnchor} onClose={() => setMenuAnchor(null)} anchorOrigin={{ vertical: 'bottom', horizontal: 'right' }} transformOrigin={{ vertical: 'top', horizontal: 'right' }}>
                <MenuItem component={RouterLink} to="/account/profile" onClick={() => setMenuAnchor(null)}>
                  My profile
                </MenuItem>
                <MenuItem component={RouterLink} to="/account/sessions" onClick={() => setMenuAnchor(null)}>
                  Active sessions
                </MenuItem>
                <Divider />
                <MenuItem onClick={handleSignOut}>
                  <ListItemIcon>
                    <Logout fontSize="small" />
                  </ListItemIcon>
                  Sign out
                </MenuItem>
              </Menu>
            </Toolbar>
          </AppBar>
          <Box component="main" id="main" ref={main} tabIndex={-1} sx={{ flex: 1, minHeight: 0, overflowY: 'auto', p: { xs: 2, sm: 3, md: 4 }, outline: 'none' }}>
            <Box key={pathname} className="admin-route" sx={{ minWidth: 0 }}>
              <Outlet />
            </Box>
          </Box>
        </Box>
      </Box>

      <Dialog open={idle.secondsLeft !== null} aria-labelledby="idle-title">
        <DialogTitle id="idle-title">Are you still there?</DialogTitle>
        <DialogContent>
          <DialogContentText>For security, you'll be signed out in {idle.secondsLeft} seconds.</DialogContentText>
        </DialogContent>
        <DialogActions>
          <Button onClick={handleSignOut}>Sign out</Button>
          <Button variant="contained" onClick={idle.reset} autoFocus>
            Stay signed in
          </Button>
        </DialogActions>
      </Dialog>
    </Box>
  );
}
