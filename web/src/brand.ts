/** The product name. Deployments can rename it with VITE_APP_NAME at build time. */
export const DEFAULT_APP_NAME = 'Podclip';

export function appNameFrom(value: unknown): string {
  return typeof value === 'string' && value.trim() ? value.trim() : DEFAULT_APP_NAME;
}

export const APP_NAME = appNameFrom(import.meta.env.VITE_APP_NAME);
