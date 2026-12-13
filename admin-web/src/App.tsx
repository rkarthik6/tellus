import { useState } from 'react';
import { RouterProvider } from 'react-router';
import { QueryClient, QueryClientProvider } from '@tanstack/react-query';
import { isUnauthenticated } from './api/errors';
import { AuthProvider } from './auth/AuthContext';
import { createRouter } from './routes/router';
import { AdminThemeProvider } from './theme/AdminThemeProvider';

function createQueryClient() {
  return new QueryClient({
    defaultOptions: {
      queries: {
        staleTime: 30_000,
        refetchOnWindowFocus: true,
        // Never retry an expired session or a permission failure.
        retry: (count, error) => !isUnauthenticated(error) && count < 2,
      },
      mutations: { retry: false },
    },
  });
}

export function App() {
  const [queryClient] = useState(createQueryClient);
  const [router] = useState(createRouter);
  return (
    <AdminThemeProvider>
      <QueryClientProvider client={queryClient}>
        <AuthProvider>
          <RouterProvider router={router} />
        </AuthProvider>
      </QueryClientProvider>
    </AdminThemeProvider>
  );
}
