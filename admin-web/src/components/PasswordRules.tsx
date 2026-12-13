import { List, ListItem, ListItemIcon, ListItemText } from '@mui/material';
import CheckCircle from '@mui/icons-material/CheckCircle';
import RadioButtonUnchecked from '@mui/icons-material/RadioButtonUnchecked';
import { PASSWORD_RULES } from '../utils/validation';

export function PasswordRules({ value }: { value: string }) {
  return (
    <List dense disablePadding aria-label="Password requirements">
      {PASSWORD_RULES.map((rule) => {
        const ok = rule.test(value);
        return (
          <ListItem key={rule.label} disableGutters sx={{ py: 0 }}>
            <ListItemIcon sx={{ minWidth: 28 }}>
              {ok ? <CheckCircle fontSize="small" color="success" /> : <RadioButtonUnchecked fontSize="small" color="disabled" />}
            </ListItemIcon>
            <ListItemText primary={rule.label} slotProps={{ primary: { variant: 'body2', color: ok ? 'text.primary' : 'text.secondary' } }} />
          </ListItem>
        );
      })}
    </List>
  );
}
