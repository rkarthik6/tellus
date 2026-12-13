import { useEffect } from 'react';
import { useQuery } from '@tanstack/react-query';
import { fetchAppName } from '../api';

/** The editable app name (ADM-109, 0048). Shows "pitchGo" until loaded; also sets the browser tab title. */
export function useAppName(): string {
  const q = useQuery({ queryKey: ['branding'], queryFn: fetchAppName, staleTime: 60_000 });
  const name = q.data ?? 'pitchGo';
  useEffect(() => {
    document.title = `${name} admin`;
  }, [name]);
  return name;
}
