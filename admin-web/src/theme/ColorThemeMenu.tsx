import { useState } from 'react';
import { Box, IconButton, ListItemIcon, ListItemText, Menu, MenuItem, Tooltip, useMediaQuery } from '@mui/material';
import PaletteOutlined from '@mui/icons-material/PaletteOutlined';
import Check from '@mui/icons-material/Check';
import { useAdminColorTheme } from './AdminThemeProvider';
import { adminPalettes, type AdminPalette } from './theme';

export function ColorThemeMenu() {
  const { palette, selectPalette } = useAdminColorTheme();
  const [anchor, setAnchor] = useState<HTMLElement | null>(null);
  const reduceMotion = useMediaQuery('(prefers-reduced-motion: reduce)');

  return (
    <>
      <Tooltip title={`Color theme: ${adminPalettes[palette].label}`}>
        <IconButton id="admin-color-theme-button" aria-label="Color theme" aria-haspopup="menu"
                    aria-expanded={!!anchor} aria-controls={anchor ? 'admin-color-theme-menu' : undefined}
                    onClick={(event) => setAnchor(event.currentTarget)} color="primary">
          <PaletteOutlined />
        </IconButton>
      </Tooltip>
      <Menu anchorEl={anchor} open={!!anchor} transitionDuration={reduceMotion ? 0 : 'auto'}
            onClose={() => setAnchor(null)} slotProps={{ list: { id: 'admin-color-theme-menu', 'aria-labelledby': 'admin-color-theme-button' } }}>
        {(Object.keys(adminPalettes) as AdminPalette[]).map((option) => (
          <MenuItem key={option} role="menuitemradio" aria-checked={palette === option} selected={palette === option}
                    onClick={() => { selectPalette(option); setAnchor(null); }}>
            <ListItemIcon>
              <Box sx={{ width: 18, height: 18, borderRadius: '50%', bgcolor: adminPalettes[option].primary }} />
            </ListItemIcon>
            <ListItemText sx={{ pr: 3 }}>{adminPalettes[option].label}</ListItemText>
            {palette === option && <Check fontSize="small" aria-hidden />}
          </MenuItem>
        ))}
      </Menu>
    </>
  );
}
