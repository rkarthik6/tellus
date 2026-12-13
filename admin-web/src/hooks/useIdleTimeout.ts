import { useCallback, useEffect, useRef, useState } from 'react';

const EVENTS = ['pointerdown', 'keydown', 'wheel', 'touchstart', 'scroll'] as const;

/**
 * Tracks user activity. Returns seconds left once the warning window starts,
 * and calls onTimeout when the admin has been idle for timeoutMs.
 */
export function useIdleTimeout({ timeoutMs, warnMs, onTimeout }: { timeoutMs: number; warnMs: number; onTimeout: () => void }) {
  const lastActivity = useRef(Date.now());
  const [secondsLeft, setSecondsLeft] = useState<number | null>(null);
  const onTimeoutRef = useRef(onTimeout);
  onTimeoutRef.current = onTimeout;

  const reset = useCallback(() => {
    lastActivity.current = Date.now();
    setSecondsLeft(null);
  }, []);

  useEffect(() => {
    let warned = false;
    const markActive = () => {
      // Once the warning shows, only the explicit "Stay signed in" button extends the session.
      if (!warned) lastActivity.current = Date.now();
    };
    EVENTS.forEach((e) => window.addEventListener(e, markActive, { passive: true }));
    const timer = window.setInterval(() => {
      const remaining = timeoutMs - (Date.now() - lastActivity.current);
      if (remaining <= 0) {
        window.clearInterval(timer);
        onTimeoutRef.current();
      } else if (remaining <= warnMs) {
        warned = true;
        setSecondsLeft(Math.ceil(remaining / 1000));
      } else {
        warned = false;
        setSecondsLeft(null);
      }
    }, 1000);
    return () => {
      window.clearInterval(timer);
      EVENTS.forEach((e) => window.removeEventListener(e, markActive));
    };
  }, [timeoutMs, warnMs]);

  return { secondsLeft, reset };
}
