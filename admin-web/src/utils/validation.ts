import { z } from 'zod';

export const emailSchema = z.string().trim().min(1, 'Enter your email address.').pipe(z.email('Enter a valid email address.'));

/** Admin password policy. The backend must enforce the same rules. */
export const PASSWORD_RULES: { label: string; test: (v: string) => boolean }[] = [
  { label: 'At least 12 characters', test: (v) => v.length >= 12 },
  { label: 'An uppercase letter', test: (v) => /[A-Z]/.test(v) },
  { label: 'A lowercase letter', test: (v) => /[a-z]/.test(v) },
  { label: 'A number', test: (v) => /[0-9]/.test(v) },
  { label: 'A symbol', test: (v) => /[^A-Za-z0-9]/.test(v) },
];

export const newPasswordSchema = z
  .string()
  .max(128, 'Use 128 characters or fewer.')
  .refine((v) => PASSWORD_RULES.every((r) => r.test(v)), 'Password does not meet all the requirements.');

export const mfaCodeSchema = z.string().regex(/^[0-9]{6}$/, 'Enter the 6-digit code.');

export const indianPhoneSchema = z
  .string()
  .trim()
  .refine((v) => v === '' || /^\+91[6-9][0-9]{9}$/.test(v), 'Use the format +91 followed by a 10-digit mobile number.');
