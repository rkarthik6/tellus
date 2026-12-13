import type { UseFormRegisterReturn } from 'react-hook-form';

/** Adapts react-hook-form's register() for MUI TextField, which needs the ref on the inner input. */
export function muiField<T extends string>({ ref, ...rest }: UseFormRegisterReturn<T>) {
  return { inputRef: ref, ...rest };
}
