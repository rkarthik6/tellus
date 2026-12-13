import type { ComponentType } from 'react';
import { createBrowserRouter, Outlet, type RouteObject } from 'react-router';
import { ForgotPasswordPage } from '../auth/pages/ForgotPasswordPage';
import { LoginPage } from '../auth/pages/LoginPage';
import { MfaPage } from '../auth/pages/MfaPage';
import { ResetPasswordPage } from '../auth/pages/ResetPasswordPage';
import { BookingDetailPage } from '../features/bookings/BookingDetailPage';
import { AllBookingsPage, CancelledBookingsPage, CompletedBookingsPage, UpcomingBookingsPage } from '../features/bookings/BookingsListPage';
import { ExpiredHoldsPage } from '../features/bookings/ExpiredHoldsPage';
import { BookingConflictsPage, ManualBookingsPage, ReschedulesPage } from '../features/bookings/OpsPages';
import { BannersPage, CampaignsPage, CouponsPage, FaqsPage, FeaturedGroundsPage, LegalDocumentsPage, PromotionsPage, PushNotificationsPage } from '../features/marketing/MarketingPages';
import { BookingDisputesPage, GroundComplaintsPage, PaymentDisputesPage, ReviewModerationPage, SupportDashboardPage, TicketDetailPage, TicketsPage } from '../features/support/SupportPages';
import {
  CommissionConfigPage,
  CommissionEarningsPage,
  FailedPaymentsPage,
  FinanceDashboardPage,
  InvoicesPage,
  LedgerPage,
  PaymentDetailPage,
  PaymentsPage,
  ReconciliationPage,
  RefundApprovalPage,
  RefundDetailPage,
  RefundsPage,
  SettlementApprovalPage,
  SettlementDetailPage,
  SettlementsPage,
} from '../features/finance/FinancePages';
import {
  AcquisitionReportPage,
  BookingReportPage,
  CancellationReportPage,
  CityReportPage,
  GroundPerformancePage,
  OccupancyReportPage,
  OwnerPerformancePage,
  ReportExportsPage,
  RevenueReportPage,
} from '../features/reports/ReportPages';
import {
  AdminSessionsPage,
  AdminUsersPage,
  ApprovalWorkflowsPage,
  AuditLogsPage,
  IncidentsPage,
  InvitationsPage,
  LoginAttemptsPage,
  PermissionsPage,
  PrivacyRetentionPage,
  RolesPage,
} from '../features/security/SecurityPages';
import { MatchSessionPage } from '../features/bookings/MatchSessionPage';
import { ChangePasswordPage } from '../features/account/ChangePasswordPage';
import { ProfilePage } from '../features/account/ProfilePage';
import { SessionsPage } from '../features/account/SessionsPage';
import { BookingAnalyticsPage } from '../features/dashboard/BookingAnalyticsPage';
import { DashboardPage } from '../features/dashboard/DashboardPage';
import { PendingActionsPage } from '../features/dashboard/PendingActionsPage';
import { RevenueAnalyticsPage } from '../features/dashboard/RevenueAnalyticsPage';
import { NotFoundPage } from '../features/errors/NotFoundPage';
import { UnauthorizedPage } from '../features/errors/UnauthorizedPage';
import { HomePage } from '../features/home/HomePage';
import { BallTypesPage, CancellationPoliciesPage, CitiesPage, CountriesPage, FacilityTypesPage, LocalitiesPage, MatchFormatsPage, StatesPage, TaxPage } from '../features/masters/MasterPages';
import { FeatureFlagsPage, FirebasePage, HealthPage, JobsPage, MaintenancePage, NotificationTemplatesPage, PaymentGatewayPage, PlatformSettingsPage } from '../features/settings/SettingsPages';
import { AllGroundsPage, AreasPage, AvailabilityPage, ClosuresPage, FacilitiesPage, GroundDetailPage, GroundVerificationPage, HoursPage, ImageModerationPage, InactiveGroundsPage, PendingGroundsPage, PricingReviewPage } from '../features/grounds/GroundPages';
import { ApplicationDetailPage, ApplicationsPage, BankVerificationPage, DecisionPage, KycPage, OwnerOrganizationPage, OwnerProfilePage, OwnersPage, SuspendedOwnersPage } from '../features/owners/OwnerPages';
import { PlannedScreen } from '../features/planned/PlannedScreen';
import { CustomerActivityPage } from '../features/users/CustomerActivityPage';
import { CustomerBookingsPage } from '../features/users/CustomerBookingsPage';
import { CustomerDetailPage } from '../features/users/CustomerDetailPage';
import { CustomerTransactionsPage } from '../features/users/CustomerTransactionsPage';
import { DeletionRequestsPage } from '../features/users/DeletionRequestsPage';
import { SuspendedUsersPage } from '../features/users/SuspendedUsersPage';
import { CustomersPage } from '../features/users/CustomersPage';
import { AppShell } from '../layouts/AppShell';
import { RedirectIfSignedIn, RequireAccess, RequireAuth } from './guards';
import { SCREENS } from './screens';

/** Built screens. Any registered screen missing here renders PlannedScreen. */
const PAGES: Record<string, ComponentType> = {
  // Master data and settings (0030)
  'ADM-066': CountriesPage,
  'ADM-067': StatesPage,
  'ADM-068': CitiesPage,
  'ADM-069': LocalitiesPage,
  'ADM-070': BallTypesPage,
  'ADM-071': MatchFormatsPage,
  'ADM-072': FacilityTypesPage,
  'ADM-073': CancellationPoliciesPage,
  'ADM-074': TaxPage,
  'ADM-109': PlatformSettingsPage,
  'ADM-110': PaymentGatewayPage,
  'ADM-111': FirebasePage,
  'ADM-112': NotificationTemplatesPage,
  'ADM-113': FeatureFlagsPage,
  'ADM-114': HealthPage,
  'ADM-115': JobsPage,
  'ADM-116': MaintenancePage,
  // Owners and grounds (0028)
  'ADM-020': OwnersPage,
  'ADM-021': ApplicationsPage,
  'ADM-022': ApplicationDetailPage,
  'ADM-023': KycPage,
  'ADM-024': DecisionPage,
  'ADM-025': OwnerProfilePage,
  'ADM-026': OwnerOrganizationPage,
  'ADM-027': BankVerificationPage,
  'ADM-028': SuspendedOwnersPage,
  'ADM-029': AllGroundsPage,
  'ADM-030': PendingGroundsPage,
  'ADM-031': GroundDetailPage,
  'ADM-032': GroundVerificationPage,
  'ADM-033': ImageModerationPage,
  'ADM-034': AreasPage,
  'ADM-035': FacilitiesPage,
  'ADM-036': PricingReviewPage,
  'ADM-037': HoursPage,
  'ADM-038': ClosuresPage,
  'ADM-039': AvailabilityPage,
  'ADM-040': InactiveGroundsPage,
  'ADM-005': ProfilePage,
  'ADM-006': ChangePasswordPage,
  'ADM-007': SessionsPage,
  'ADM-008': UnauthorizedPage,
  'ADM-009': DashboardPage,
  'ADM-010': BookingAnalyticsPage,
  'ADM-011': RevenueAnalyticsPage,
  'ADM-012': PendingActionsPage,
  'ADM-013': CustomersPage,
  'ADM-014': CustomerDetailPage,
  'ADM-015': CustomerBookingsPage,
  'ADM-016': CustomerTransactionsPage,
  'ADM-017': SuspendedUsersPage,
  'ADM-018': DeletionRequestsPage,
  'ADM-019': CustomerActivityPage,
  'ADM-041': AllBookingsPage,
  'ADM-042': BookingDetailPage,
  'ADM-043': UpcomingBookingsPage,
  'ADM-044': CompletedBookingsPage,
  'ADM-045': CancelledBookingsPage,
  'ADM-046': ExpiredHoldsPage,
  'ADM-047': ReschedulesPage,
  'ADM-048': ManualBookingsPage,
  'ADM-049': BookingConflictsPage,
  // Marketing and content (0037)
  'ADM-075': BannersPage,
  'ADM-076': FeaturedGroundsPage,
  'ADM-077': CouponsPage,
  'ADM-078': PromotionsPage,
  'ADM-079': CampaignsPage,
  'ADM-080': PushNotificationsPage,
  'ADM-081': FaqsPage,
  'ADM-082': LegalDocumentsPage,
  // Customer support (0038)
  'ADM-083': SupportDashboardPage,
  'ADM-084': TicketsPage,
  'ADM-085': TicketDetailPage,
  'ADM-086': BookingDisputesPage,
  'ADM-087': PaymentDisputesPage,
  'ADM-088': GroundComplaintsPage,
  'ADM-089': ReviewModerationPage,
  'ADM-051': FinanceDashboardPage,
  'ADM-052': PaymentsPage,
  'ADM-053': PaymentDetailPage,
  'ADM-054': FailedPaymentsPage,
  'ADM-055': RefundsPage,
  'ADM-056': RefundDetailPage,
  'ADM-057': RefundApprovalPage,
  'ADM-058': CommissionConfigPage,
  'ADM-059': CommissionEarningsPage,
  'ADM-060': SettlementsPage,
  'ADM-061': SettlementDetailPage,
  'ADM-062': SettlementApprovalPage,
  'ADM-063': ReconciliationPage,
  'ADM-064': InvoicesPage,
  'ADM-065': LedgerPage,
  'ADM-090': BookingReportPage,
  'ADM-091': RevenueReportPage,
  'ADM-092': GroundPerformancePage,
  'ADM-093': OwnerPerformancePage,
  'ADM-094': AcquisitionReportPage,
  'ADM-095': OccupancyReportPage,
  'ADM-096': CancellationReportPage,
  'ADM-097': CityReportPage,
  'ADM-098': ReportExportsPage,
  'ADM-099': AdminUsersPage,
  'ADM-100': RolesPage,
  'ADM-101': PermissionsPage,
  'ADM-102': InvitationsPage,
  'ADM-103': AuditLogsPage,
  'ADM-104': LoginAttemptsPage,
  'ADM-105': IncidentsPage,
  'ADM-106': AdminSessionsPage,
  'ADM-107': ApprovalWorkflowsPage,
  'ADM-108': PrivacyRetentionPage,
  'ADM-050': MatchSessionPage,
};

const PUBLIC_PAGES: Record<string, ComponentType> = {
  'ADM-001': LoginPage,
  'ADM-002': MfaPage,
  'ADM-003': ForgotPasswordPage,
  'ADM-004': ResetPasswordPage,
};

export const routes: RouteObject[] = [
  {
    element: <Outlet />,
    children: [
      ...SCREENS.filter((s) => s.access.kind === 'public').map((s) => {
        const Page = PUBLIC_PAGES[s.id]!;
        // Reset links work even for someone signed in on this browser.
        const element = s.id === 'ADM-004' ? <Page /> : (
          <RedirectIfSignedIn>
            <Page />
          </RedirectIfSignedIn>
        );
        return { path: s.path, element };
      }),
      {
        element: (
          <RequireAuth>
            <AppShell />
          </RequireAuth>
        ),
        children: [
          { index: true, element: <HomePage /> },
          ...SCREENS.filter((s) => s.access.kind !== 'public').map((s) => {
            const Page = PAGES[s.id];
            return {
              path: s.path,
              element: <RequireAccess access={s.access}>{Page ? <Page /> : <PlannedScreen screen={s} />}</RequireAccess>,
            };
          }),
          { path: '*', element: <NotFoundPage /> },
        ],
      },
    ],
  },
];

export const createRouter = () => createBrowserRouter(routes);
