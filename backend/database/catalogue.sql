-- Candidate reconstruction; administrative migration only.
CREATE TABLE iam.users (
  id uuid NOT NULL,
  firebase_uid text NOT NULL,
  display_name text NOT NULL,
  email text,
  phone text,
  status text NOT NULL,
  created_at timestamptz NOT NULL,
  PRIMARY KEY (id),
  UNIQUE (firebase_uid)
);
CREATE TABLE iam.roles (
  id uuid NOT NULL,
  code text NOT NULL,
  name text NOT NULL,
  PRIMARY KEY (id),
  UNIQUE (code)
);
CREATE TABLE iam.permissions (
  id uuid NOT NULL,
  code text NOT NULL,
  description text NOT NULL,
  PRIMARY KEY (id),
  UNIQUE (code)
);
CREATE TABLE iam.role_permissions (
  id uuid NOT NULL,
  role_id uuid NOT NULL,
  permission_id uuid NOT NULL,
  PRIMARY KEY (id),
  UNIQUE (role_id,permission_id)
);
CREATE TABLE iam.user_roles (
  id uuid NOT NULL,
  user_id uuid NOT NULL,
  role_id uuid NOT NULL,
  PRIMARY KEY (id),
  UNIQUE (user_id,role_id)
);
CREATE TABLE iam.sessions (
  id uuid NOT NULL,
  user_id uuid NOT NULL,
  token_digest text NOT NULL,
  expires_at timestamptz NOT NULL,
  revoked_at timestamptz,
  PRIMARY KEY (id),
  UNIQUE (token_digest)
);
CREATE TABLE iam.devices (
  id uuid NOT NULL,
  user_id uuid NOT NULL,
  device_key text NOT NULL,
  platform text NOT NULL,
  last_seen_at timestamptz NOT NULL,
  PRIMARY KEY (id),
  UNIQUE (user_id,device_key)
);
CREATE TABLE iam.login_events (
  id uuid NOT NULL,
  user_id uuid,
  outcome text NOT NULL,
  occurred_at timestamptz NOT NULL,
  ip_digest text,
  PRIMARY KEY (id)
);
CREATE TABLE iam.mfa_challenges (
  id uuid NOT NULL,
  user_id uuid NOT NULL,
  challenge_digest text NOT NULL,
  expires_at timestamptz NOT NULL,
  consumed_at timestamptz,
  PRIMARY KEY (id)
);
CREATE TABLE iam.user_preferences (
  id uuid NOT NULL,
  user_id uuid NOT NULL,
  locale text NOT NULL,
  timezone text NOT NULL,
  PRIMARY KEY (id),
  UNIQUE (user_id)
);
CREATE TABLE iam.account_status_history (
  id uuid NOT NULL,
  user_id uuid NOT NULL,
  previous_status text,
  new_status text NOT NULL,
  changed_at timestamptz NOT NULL,
  PRIMARY KEY (id)
);
CREATE TABLE iam.refresh_tokens (
  id uuid NOT NULL,
  session_id uuid NOT NULL,
  digest text NOT NULL,
  expires_at timestamptz NOT NULL,
  revoked_at timestamptz,
  PRIMARY KEY (id),
  UNIQUE (digest)
);
CREATE TABLE master.countries (
  id uuid NOT NULL,
  code text NOT NULL,
  name text NOT NULL,
  PRIMARY KEY (id),
  UNIQUE (code)
);
CREATE TABLE master.states (
  id uuid NOT NULL,
  country_id uuid NOT NULL,
  code text NOT NULL,
  name text NOT NULL,
  PRIMARY KEY (id),
  UNIQUE (country_id,code)
);
CREATE TABLE master.cities (
  id uuid NOT NULL,
  state_id uuid NOT NULL,
  name text NOT NULL,
  PRIMARY KEY (id),
  UNIQUE (state_id,name)
);
CREATE TABLE master.ball_types (
  id uuid NOT NULL,
  code text NOT NULL,
  name text NOT NULL,
  PRIMARY KEY (id),
  UNIQUE (code)
);
CREATE TABLE master.match_formats (
  id uuid NOT NULL,
  code text NOT NULL,
  name text NOT NULL,
  overs integer,
  PRIMARY KEY (id),
  UNIQUE (code),
  CHECK (overs > 0)
);
CREATE TABLE master.facility_types (
  id uuid NOT NULL,
  code text NOT NULL,
  name text NOT NULL,
  PRIMARY KEY (id),
  UNIQUE (code)
);
CREATE TABLE master.surface_types (
  id uuid NOT NULL,
  code text NOT NULL,
  name text NOT NULL,
  PRIMARY KEY (id),
  UNIQUE (code)
);
CREATE TABLE master.currencies (
  id uuid NOT NULL,
  code text NOT NULL,
  minor_digits integer NOT NULL,
  PRIMARY KEY (id),
  UNIQUE (code),
  CHECK (minor_digits >= 0)
);
CREATE TABLE master.languages (
  id uuid NOT NULL,
  code text NOT NULL,
  name text NOT NULL,
  PRIMARY KEY (id),
  UNIQUE (code)
);
CREATE TABLE master.cancellation_reasons (
  id uuid NOT NULL,
  code text NOT NULL,
  description text NOT NULL,
  PRIMARY KEY (id),
  UNIQUE (code)
);
CREATE TABLE master.document_types (
  id uuid NOT NULL,
  code text NOT NULL,
  name text NOT NULL,
  PRIMARY KEY (id),
  UNIQUE (code)
);
CREATE TABLE master.tax_categories (
  id uuid NOT NULL,
  code text NOT NULL,
  name text NOT NULL,
  rate_bps integer NOT NULL,
  PRIMARY KEY (id),
  UNIQUE (code),
  CHECK (rate_bps BETWEEN 0 AND 10000)
);
CREATE TABLE organization.settings (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  timezone text NOT NULL,
  currency text NOT NULL,
  PRIMARY KEY (organization_id,id),
  UNIQUE (organization_id)
);
CREATE TABLE organization.members (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  user_id uuid NOT NULL,
  status text NOT NULL,
  PRIMARY KEY (organization_id,id),
  UNIQUE (organization_id,user_id)
);
CREATE TABLE organization.member_roles (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  member_id uuid NOT NULL,
  role_id uuid NOT NULL,
  PRIMARY KEY (organization_id,id),
  UNIQUE (organization_id,member_id,role_id)
);
CREATE TABLE organization.invitations (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  email text NOT NULL,
  token_digest text NOT NULL,
  expires_at timestamptz NOT NULL,
  status text NOT NULL,
  PRIMARY KEY (organization_id,id),
  UNIQUE (token_digest)
);
CREATE TABLE organization.verification_requests (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  submitted_by uuid NOT NULL,
  status text NOT NULL,
  submitted_at timestamptz NOT NULL,
  PRIMARY KEY (organization_id,id)
);
CREATE TABLE organization.verification_documents (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  request_id uuid NOT NULL,
  document_type_id uuid NOT NULL,
  file_id uuid NOT NULL,
  PRIMARY KEY (organization_id,id)
);
CREATE TABLE organization.ground_assignments (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  member_id uuid NOT NULL,
  ground_id uuid NOT NULL,
  PRIMARY KEY (organization_id,id),
  UNIQUE (organization_id,member_id,ground_id)
);
CREATE TABLE organization.ownership_transfers (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  from_user_id uuid NOT NULL,
  to_user_id uuid NOT NULL,
  status text NOT NULL,
  requested_at timestamptz NOT NULL,
  PRIMARY KEY (organization_id,id)
);
CREATE TABLE organization.status_history (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  status text NOT NULL,
  changed_by uuid NOT NULL,
  changed_at timestamptz NOT NULL,
  PRIMARY KEY (organization_id,id)
);
CREATE TABLE organization.contacts (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  contact_name text NOT NULL,
  email text,
  phone text,
  PRIMARY KEY (organization_id,id)
);
CREATE TABLE organization.addresses (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  city_id uuid NOT NULL,
  address_line text NOT NULL,
  postal_code text NOT NULL,
  PRIMARY KEY (organization_id,id)
);
CREATE TABLE venue.ground_addresses (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  ground_id uuid NOT NULL,
  city_id uuid NOT NULL,
  address_line text NOT NULL,
  postal_code text NOT NULL,
  location geography(Point,4326) NOT NULL,
  PRIMARY KEY (organization_id,id),
  UNIQUE (organization_id,ground_id)
);
CREATE TABLE venue.ground_facilities (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  ground_id uuid NOT NULL,
  facility_type_id uuid NOT NULL,
  PRIMARY KEY (organization_id,id),
  UNIQUE (organization_id,ground_id,facility_type_id)
);
CREATE TABLE venue.ground_media (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  ground_id uuid NOT NULL,
  file_id uuid NOT NULL,
  sort_order integer NOT NULL,
  PRIMARY KEY (organization_id,id),
  CHECK (sort_order >= 0)
);
CREATE TABLE venue.area_ball_types (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  area_id uuid NOT NULL,
  ball_type_id uuid NOT NULL,
  PRIMARY KEY (organization_id,id),
  UNIQUE (organization_id,area_id,ball_type_id)
);
CREATE TABLE venue.area_match_formats (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  area_id uuid NOT NULL,
  format_id uuid NOT NULL,
  PRIMARY KEY (organization_id,id),
  UNIQUE (organization_id,area_id,format_id)
);
CREATE TABLE venue.area_surfaces (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  area_id uuid NOT NULL,
  surface_id uuid NOT NULL,
  PRIMARY KEY (organization_id,id),
  UNIQUE (organization_id,area_id,surface_id)
);
CREATE TABLE venue.operating_hours (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  area_id uuid NOT NULL,
  weekday smallint NOT NULL,
  opens_at time NOT NULL,
  closes_at time NOT NULL,
  PRIMARY KEY (organization_id,id),
  CHECK (weekday BETWEEN 0 AND 6)
);
CREATE TABLE venue.special_hours (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  area_id uuid NOT NULL,
  local_date date NOT NULL,
  opens_at time,
  closes_at time,
  closed boolean NOT NULL,
  PRIMARY KEY (organization_id,id),
  UNIQUE (organization_id,area_id,local_date)
);
CREATE TABLE venue.price_rules (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  area_id uuid NOT NULL,
  amount_minor bigint NOT NULL,
  starts_at timestamptz NOT NULL,
  ends_at timestamptz NOT NULL,
  priority integer NOT NULL,
  PRIMARY KEY (organization_id,id),
  CHECK (amount_minor >= 0),
  CHECK (priority >= 0),
  CHECK (ends_at > starts_at)
);
CREATE TABLE venue.booking_policies (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  ground_id uuid NOT NULL,
  version integer NOT NULL,
  hold_seconds integer NOT NULL,
  effective_at timestamptz NOT NULL,
  PRIMARY KEY (organization_id,id),
  UNIQUE (organization_id,ground_id,version),
  CHECK (version > 0),
  CHECK (hold_seconds > 0)
);
CREATE TABLE venue.cancellation_rules (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  policy_id uuid NOT NULL,
  notice_minutes integer NOT NULL,
  refund_bps integer NOT NULL,
  PRIMARY KEY (organization_id,id),
  UNIQUE (organization_id,policy_id,notice_minutes),
  CHECK (notice_minutes >= 0),
  CHECK (refund_bps BETWEEN 0 AND 10000)
);
CREATE TABLE venue.ground_verifications (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  ground_id uuid NOT NULL,
  reviewer_id uuid,
  status text NOT NULL,
  reviewed_at timestamptz,
  PRIMARY KEY (organization_id,id)
);
CREATE TABLE venue.ground_status_history (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  ground_id uuid NOT NULL,
  status text NOT NULL,
  changed_at timestamptz NOT NULL,
  PRIMARY KEY (organization_id,id)
);
CREATE TABLE venue.resource_mapping_history (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  area_id uuid NOT NULL,
  resource_id uuid NOT NULL,
  action text NOT NULL,
  changed_at timestamptz NOT NULL,
  PRIMARY KEY (organization_id,id)
);
CREATE TABLE reservation.quotes (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  area_id uuid NOT NULL,
  user_id uuid NOT NULL,
  period tstzrange NOT NULL,
  total_minor bigint NOT NULL,
  expires_at timestamptz NOT NULL,
  side text NOT NULL,
  PRIMARY KEY (organization_id,id),
  CHECK (NOT isempty(period) AND lower_inc(period) AND NOT upper_inc(period) AND NOT lower_inf(period) AND NOT upper_inf(period)),
  CHECK (total_minor >= 0)
);
CREATE TABLE reservation.quote_lines (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  quote_id uuid NOT NULL,
  description text NOT NULL,
  amount_minor bigint NOT NULL,
  PRIMARY KEY (organization_id,id),
  CHECK (amount_minor >= 0)
);
CREATE TABLE reservation.holds (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  quote_id uuid NOT NULL,
  session_id uuid NOT NULL,
  expires_at timestamptz NOT NULL,
  status text NOT NULL,
  PRIMARY KEY (organization_id,id)
);
CREATE TABLE reservation.bookings (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  session_id uuid NOT NULL,
  user_id uuid NOT NULL,
  quote_id uuid,
  status text NOT NULL,
  total_minor bigint NOT NULL,
  created_at timestamptz NOT NULL,
  PRIMARY KEY (organization_id,id),
  CHECK (total_minor >= 0)
);
CREATE TABLE reservation.booking_status_history (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  booking_id uuid NOT NULL,
  status text NOT NULL,
  changed_at timestamptz NOT NULL,
  actor_id uuid,
  PRIMARY KEY (organization_id,id)
);
CREATE TABLE reservation.booking_price_snapshots (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  booking_id uuid NOT NULL,
  version integer NOT NULL,
  total_minor bigint NOT NULL,
  policy_version integer NOT NULL,
  PRIMARY KEY (organization_id,id),
  UNIQUE (organization_id,booking_id,version),
  CHECK (version > 0),
  CHECK (total_minor >= 0),
  CHECK (policy_version > 0)
);
CREATE TABLE reservation.cancellation_quotes (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  booking_id uuid NOT NULL,
  refund_minor bigint NOT NULL,
  expires_at timestamptz NOT NULL,
  PRIMARY KEY (organization_id,id),
  CHECK (refund_minor >= 0)
);
CREATE TABLE reservation.cancellations (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  booking_id uuid NOT NULL,
  reason_id uuid NOT NULL,
  refund_minor bigint NOT NULL,
  requested_at timestamptz NOT NULL,
  PRIMARY KEY (organization_id,id),
  CHECK (refund_minor >= 0)
);
CREATE TABLE reservation.reschedule_quotes (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  booking_id uuid NOT NULL,
  target_quote_id uuid NOT NULL,
  expires_at timestamptz NOT NULL,
  PRIMARY KEY (organization_id,id)
);
CREATE TABLE reservation.reschedules (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  booking_id uuid NOT NULL,
  old_session_id uuid NOT NULL,
  new_session_id uuid NOT NULL,
  status text NOT NULL,
  PRIMARY KEY (organization_id,id)
);
CREATE TABLE reservation.checkin_tokens (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  booking_id uuid NOT NULL,
  digest text NOT NULL,
  expires_at timestamptz NOT NULL,
  consumed_at timestamptz,
  PRIMARY KEY (organization_id,id),
  UNIQUE (digest)
);
CREATE TABLE reservation.checkins (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  booking_id uuid NOT NULL,
  staff_id uuid NOT NULL,
  checked_at timestamptz NOT NULL,
  PRIMARY KEY (organization_id,id)
);
CREATE TABLE reservation.booking_notes (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  booking_id uuid NOT NULL,
  author_id uuid NOT NULL,
  note text NOT NULL,
  created_at timestamptz NOT NULL,
  PRIMARY KEY (organization_id,id)
);
CREATE TABLE reservation.maintenance_blocks (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  resource_id uuid NOT NULL,
  period tstzrange NOT NULL,
  reason text NOT NULL,
  released_at timestamptz,
  PRIMARY KEY (organization_id,id),
  CHECK (NOT isempty(period) AND lower_inc(period) AND NOT upper_inc(period) AND NOT lower_inf(period) AND NOT upper_inf(period))
);
CREATE TABLE reservation.manual_booking_details (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  booking_id uuid NOT NULL,
  staff_id uuid NOT NULL,
  customer_label text NOT NULL,
  PRIMARY KEY (organization_id,id),
  UNIQUE (organization_id,booking_id)
);
CREATE TABLE reservation.booking_participants (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  booking_id uuid NOT NULL,
  user_id uuid NOT NULL,
  PRIMARY KEY (organization_id,id),
  UNIQUE (organization_id,booking_id,user_id)
);
CREATE TABLE reservation.hold_events (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  hold_id uuid NOT NULL,
  event_type text NOT NULL,
  occurred_at timestamptz NOT NULL,
  PRIMARY KEY (organization_id,id)
);
CREATE TABLE finance.payment_orders (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  booking_id uuid,
  registration_id uuid,
  amount_minor bigint NOT NULL,
  provider_order_id text NOT NULL,
  status text NOT NULL,
  PRIMARY KEY (organization_id,id),
  UNIQUE (provider_order_id),
  CHECK (amount_minor >= 0),
  CHECK (num_nonnulls(booking_id,registration_id)=1)
);
CREATE TABLE finance.payment_attempts (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  order_id uuid NOT NULL,
  provider_payment_id text NOT NULL,
  status text NOT NULL,
  amount_minor bigint NOT NULL,
  PRIMARY KEY (organization_id,id),
  UNIQUE (provider_payment_id),
  CHECK (amount_minor >= 0)
);
CREATE TABLE finance.payment_events (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  payment_id uuid NOT NULL,
  provider_event_id text NOT NULL,
  event_type text NOT NULL,
  occurred_at timestamptz NOT NULL,
  PRIMARY KEY (organization_id,id),
  UNIQUE (provider_event_id)
);
CREATE TABLE finance.refund_requests (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  payment_id uuid NOT NULL,
  requested_by uuid NOT NULL,
  amount_minor bigint NOT NULL,
  status text NOT NULL,
  PRIMARY KEY (organization_id,id),
  CHECK (amount_minor >= 0)
);
CREATE TABLE finance.refund_events (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  refund_id uuid NOT NULL,
  provider_event_id text NOT NULL,
  status text NOT NULL,
  occurred_at timestamptz NOT NULL,
  PRIMARY KEY (organization_id,id),
  UNIQUE (provider_event_id)
);
CREATE TABLE finance.accounts (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  code text NOT NULL,
  name text NOT NULL,
  account_type text NOT NULL,
  PRIMARY KEY (organization_id,id),
  UNIQUE (organization_id,code)
);
CREATE TABLE finance.commission_rules (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  rate_bps integer NOT NULL,
  effective_at timestamptz NOT NULL,
  expires_at timestamptz,
  PRIMARY KEY (organization_id,id),
  CHECK (rate_bps BETWEEN 0 AND 10000)
);
CREATE TABLE finance.commissions (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  booking_id uuid NOT NULL,
  rule_id uuid NOT NULL,
  amount_minor bigint NOT NULL,
  PRIMARY KEY (organization_id,id),
  UNIQUE (organization_id,booking_id),
  CHECK (amount_minor >= 0)
);
CREATE TABLE finance.tax_lines (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  booking_id uuid NOT NULL,
  tax_category_id uuid NOT NULL,
  taxable_minor bigint NOT NULL,
  tax_minor bigint NOT NULL,
  PRIMARY KEY (organization_id,id),
  CHECK (taxable_minor >= 0),
  CHECK (tax_minor >= 0)
);
CREATE TABLE finance.invoices (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  booking_id uuid NOT NULL,
  invoice_number text NOT NULL,
  total_minor bigint NOT NULL,
  issued_at timestamptz NOT NULL,
  PRIMARY KEY (organization_id,id),
  UNIQUE (organization_id,invoice_number),
  CHECK (total_minor >= 0)
);
CREATE TABLE finance.invoice_lines (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  invoice_id uuid NOT NULL,
  description text NOT NULL,
  amount_minor bigint NOT NULL,
  PRIMARY KEY (organization_id,id),
  CHECK (amount_minor >= 0)
);
CREATE TABLE finance.credit_notes (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  invoice_id uuid NOT NULL,
  refund_id uuid NOT NULL,
  note_number text NOT NULL,
  amount_minor bigint NOT NULL,
  PRIMARY KEY (organization_id,id),
  UNIQUE (organization_id,note_number),
  CHECK (amount_minor >= 0)
);
CREATE TABLE finance.payout_accounts (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  provider_account_id text NOT NULL,
  masked_account text NOT NULL,
  status text NOT NULL,
  PRIMARY KEY (organization_id,id),
  UNIQUE (provider_account_id)
);
CREATE TABLE finance.payout_account_changes (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  account_id uuid NOT NULL,
  requested_by uuid NOT NULL,
  status text NOT NULL,
  proposed_provider_ref text NOT NULL,
  PRIMARY KEY (organization_id,id)
);
CREATE TABLE finance.settlements (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  account_id uuid NOT NULL,
  amount_minor bigint NOT NULL,
  status text NOT NULL,
  period tstzrange NOT NULL,
  PRIMARY KEY (organization_id,id),
  CHECK (amount_minor >= 0),
  CHECK (NOT isempty(period) AND lower_inc(period) AND NOT upper_inc(period) AND NOT lower_inf(period) AND NOT upper_inf(period))
);
CREATE TABLE finance.settlement_lines (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  settlement_id uuid NOT NULL,
  payment_id uuid NOT NULL,
  amount_minor bigint NOT NULL,
  PRIMARY KEY (organization_id,id),
  UNIQUE (organization_id,settlement_id,payment_id),
  CHECK (amount_minor >= 0)
);
CREATE TABLE finance.payouts (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  settlement_id uuid NOT NULL,
  provider_payout_id text NOT NULL,
  amount_minor bigint NOT NULL,
  status text NOT NULL,
  PRIMARY KEY (organization_id,id),
  UNIQUE (provider_payout_id),
  CHECK (amount_minor >= 0)
);
CREATE TABLE finance.reconciliation_runs (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  started_at timestamptz NOT NULL,
  completed_at timestamptz,
  status text NOT NULL,
  PRIMARY KEY (organization_id,id)
);
CREATE TABLE finance.reconciliation_items (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  run_id uuid NOT NULL,
  provider_reference text NOT NULL,
  expected_minor bigint NOT NULL,
  actual_minor bigint NOT NULL,
  status text NOT NULL,
  PRIMARY KEY (organization_id,id),
  CHECK (expected_minor >= 0),
  CHECK (actual_minor >= 0)
);
CREATE TABLE finance.approvals (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  refund_request_id uuid,
  payout_change_id uuid,
  settlement_id uuid,
  maker_id uuid NOT NULL,
  checker_id uuid NOT NULL,
  decision text NOT NULL,
  decided_at timestamptz NOT NULL,
  PRIMARY KEY (organization_id,id),
  CHECK (maker_id <> checker_id),
  CHECK (num_nonnulls(refund_request_id,payout_change_id,settlement_id)=1)
);
CREATE TABLE cricket.players (
  id uuid NOT NULL,
  user_id uuid NOT NULL,
  display_name text NOT NULL,
  batting_style text,
  bowling_style text,
  visibility text NOT NULL,
  PRIMARY KEY (id),
  UNIQUE (user_id)
);
CREATE TABLE cricket.teams (
  id uuid NOT NULL,
  captain_id uuid NOT NULL,
  name text NOT NULL,
  status text NOT NULL,
  PRIMARY KEY (id)
);
CREATE TABLE cricket.team_members (
  id uuid NOT NULL,
  team_id uuid NOT NULL,
  player_id uuid NOT NULL,
  role text NOT NULL,
  PRIMARY KEY (id),
  UNIQUE (team_id,player_id)
);
CREATE TABLE cricket.team_invitations (
  id uuid NOT NULL,
  team_id uuid NOT NULL,
  user_id uuid NOT NULL,
  token_digest text NOT NULL,
  expires_at timestamptz NOT NULL,
  status text NOT NULL,
  PRIMARY KEY (id),
  UNIQUE (token_digest)
);
CREATE TABLE cricket.team_join_requests (
  id uuid NOT NULL,
  team_id uuid NOT NULL,
  player_id uuid NOT NULL,
  status text NOT NULL,
  requested_at timestamptz NOT NULL,
  PRIMARY KEY (id)
);
CREATE TABLE cricket.captain_transfers (
  id uuid NOT NULL,
  team_id uuid NOT NULL,
  from_player_id uuid NOT NULL,
  to_player_id uuid NOT NULL,
  status text NOT NULL,
  PRIMARY KEY (id)
);
CREATE TABLE cricket.opponent_requests (
  id uuid NOT NULL,
  team_id uuid NOT NULL,
  city_id uuid NOT NULL,
  ball_type_id uuid NOT NULL,
  format_id uuid NOT NULL,
  period tstzrange NOT NULL,
  status text NOT NULL,
  PRIMARY KEY (id),
  CHECK (NOT isempty(period) AND lower_inc(period) AND NOT upper_inc(period) AND NOT lower_inf(period) AND NOT upper_inf(period))
);
CREATE TABLE cricket.opponent_responses (
  id uuid NOT NULL,
  request_id uuid NOT NULL,
  team_id uuid NOT NULL,
  status text NOT NULL,
  PRIMARY KEY (id),
  UNIQUE (request_id,team_id)
);
CREATE TABLE cricket.matches (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  session_id uuid,
  team_a_id uuid NOT NULL,
  team_b_id uuid NOT NULL,
  format_id uuid NOT NULL,
  status text NOT NULL,
  PRIMARY KEY (organization_id,id),
  CHECK (team_a_id <> team_b_id)
);
CREATE TABLE cricket.match_players (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  match_id uuid NOT NULL,
  player_id uuid NOT NULL,
  team_id uuid NOT NULL,
  PRIMARY KEY (organization_id,id),
  UNIQUE (organization_id,match_id,player_id)
);
CREATE TABLE cricket.match_officials (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  match_id uuid NOT NULL,
  user_id uuid NOT NULL,
  role text NOT NULL,
  PRIMARY KEY (organization_id,id),
  UNIQUE (organization_id,match_id,user_id,role)
);
CREATE TABLE cricket.tosses (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  match_id uuid NOT NULL,
  winning_team_id uuid NOT NULL,
  decision text NOT NULL,
  PRIMARY KEY (organization_id,id),
  UNIQUE (organization_id,match_id)
);
CREATE TABLE cricket.innings (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  match_id uuid NOT NULL,
  batting_team_id uuid NOT NULL,
  innings_number integer NOT NULL,
  status text NOT NULL,
  PRIMARY KEY (organization_id,id),
  UNIQUE (organization_id,match_id,innings_number),
  CHECK (innings_number > 0)
);
CREATE TABLE cricket.deliveries (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  innings_id uuid NOT NULL,
  sequence_no integer NOT NULL,
  batter_id uuid NOT NULL,
  bowler_id uuid NOT NULL,
  runs integer NOT NULL,
  extras integer NOT NULL,
  PRIMARY KEY (organization_id,id),
  UNIQUE (organization_id,innings_id,sequence_no),
  CHECK (sequence_no > 0),
  CHECK (runs >= 0),
  CHECK (extras >= 0)
);
CREATE TABLE cricket.wickets (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  delivery_id uuid NOT NULL,
  player_id uuid NOT NULL,
  dismissal_type text NOT NULL,
  PRIMARY KEY (organization_id,id),
  UNIQUE (organization_id,delivery_id)
);
CREATE TABLE cricket.scoring_corrections (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  delivery_id uuid NOT NULL,
  actor_id uuid NOT NULL,
  reason text NOT NULL,
  replacement_runs integer NOT NULL,
  created_at timestamptz NOT NULL,
  PRIMARY KEY (organization_id,id),
  CHECK (replacement_runs >= 0)
);
CREATE TABLE cricket.match_results (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  match_id uuid NOT NULL,
  winning_team_id uuid,
  result_type text NOT NULL,
  published_at timestamptz NOT NULL,
  PRIMARY KEY (organization_id,id),
  UNIQUE (organization_id,match_id)
);
CREATE TABLE cricket.player_statistics (
  id uuid NOT NULL,
  player_id uuid NOT NULL,
  format_id uuid NOT NULL,
  matches integer NOT NULL,
  runs integer NOT NULL,
  wickets integer NOT NULL,
  PRIMARY KEY (id),
  UNIQUE (player_id,format_id),
  CHECK (matches >= 0),
  CHECK (runs >= 0),
  CHECK (wickets >= 0)
);
CREATE TABLE cricket.team_statistics (
  id uuid NOT NULL,
  team_id uuid NOT NULL,
  format_id uuid NOT NULL,
  played integer NOT NULL,
  won integer NOT NULL,
  PRIMARY KEY (id),
  UNIQUE (team_id,format_id),
  CHECK (played >= 0),
  CHECK (won >= 0)
);
CREATE TABLE cricket.score_events (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  match_id uuid NOT NULL,
  sequence_no integer NOT NULL,
  event_type text NOT NULL,
  occurred_at timestamptz NOT NULL,
  PRIMARY KEY (organization_id,id),
  UNIQUE (organization_id,match_id,sequence_no),
  CHECK (sequence_no > 0)
);
CREATE TABLE tournament.tournaments (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  name text NOT NULL,
  format text NOT NULL,
  status text NOT NULL,
  starts_at timestamptz NOT NULL,
  ends_at timestamptz NOT NULL,
  PRIMARY KEY (organization_id,id),
  CHECK (ends_at > starts_at)
);
CREATE TABLE tournament.rules (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  tournament_id uuid NOT NULL,
  version integer NOT NULL,
  rules_text text NOT NULL,
  PRIMARY KEY (organization_id,id),
  UNIQUE (organization_id,tournament_id,version),
  CHECK (version > 0)
);
CREATE TABLE tournament.venues (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  tournament_id uuid NOT NULL,
  ground_id uuid NOT NULL,
  PRIMARY KEY (organization_id,id),
  UNIQUE (organization_id,tournament_id,ground_id)
);
CREATE TABLE tournament.registrations (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  tournament_id uuid NOT NULL,
  team_id uuid NOT NULL,
  fee_minor bigint NOT NULL,
  status text NOT NULL,
  PRIMARY KEY (organization_id,id),
  UNIQUE (organization_id,tournament_id,team_id),
  CHECK (fee_minor >= 0)
);
CREATE TABLE tournament.registration_players (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  registration_id uuid NOT NULL,
  player_id uuid NOT NULL,
  PRIMARY KEY (organization_id,id),
  UNIQUE (organization_id,registration_id,player_id)
);
CREATE TABLE tournament.stages (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  tournament_id uuid NOT NULL,
  name text NOT NULL,
  sequence_no integer NOT NULL,
  PRIMARY KEY (organization_id,id),
  UNIQUE (organization_id,tournament_id,sequence_no),
  CHECK (sequence_no > 0)
);
CREATE TABLE tournament.groups (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  stage_id uuid NOT NULL,
  name text NOT NULL,
  PRIMARY KEY (organization_id,id),
  UNIQUE (organization_id,stage_id,name)
);
CREATE TABLE tournament.group_teams (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  group_id uuid NOT NULL,
  registration_id uuid NOT NULL,
  PRIMARY KEY (organization_id,id),
  UNIQUE (organization_id,group_id,registration_id)
);
CREATE TABLE tournament.fixtures (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  stage_id uuid NOT NULL,
  team_a_id uuid,
  team_b_id uuid,
  match_id uuid,
  scheduled_at timestamptz,
  status text NOT NULL,
  PRIMARY KEY (organization_id,id)
);
CREATE TABLE tournament.fixture_reservations (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  fixture_id uuid NOT NULL,
  booking_id uuid NOT NULL,
  PRIMARY KEY (organization_id,id),
  UNIQUE (organization_id,fixture_id,booking_id)
);
CREATE TABLE tournament.standings (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  group_id uuid NOT NULL,
  registration_id uuid NOT NULL,
  points integer NOT NULL,
  played integer NOT NULL,
  won integer NOT NULL,
  PRIMARY KEY (organization_id,id),
  UNIQUE (organization_id,group_id,registration_id),
  CHECK (points >= 0),
  CHECK (played >= 0),
  CHECK (won >= 0)
);
CREATE TABLE tournament.bracket_edges (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  source_fixture_id uuid NOT NULL,
  target_fixture_id uuid NOT NULL,
  outcome text NOT NULL,
  target_side text NOT NULL,
  PRIMARY KEY (organization_id,id),
  UNIQUE (organization_id,target_fixture_id,target_side)
);
CREATE TABLE tournament.officials (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  tournament_id uuid NOT NULL,
  user_id uuid NOT NULL,
  role text NOT NULL,
  PRIMARY KEY (organization_id,id),
  UNIQUE (organization_id,tournament_id,user_id,role)
);
CREATE TABLE tournament.status_history (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  tournament_id uuid NOT NULL,
  status text NOT NULL,
  changed_at timestamptz NOT NULL,
  PRIMARY KEY (organization_id,id)
);
CREATE TABLE engagement.favourites (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  ground_id uuid NOT NULL,
  user_id uuid NOT NULL,
  PRIMARY KEY (organization_id,id),
  UNIQUE (organization_id,ground_id,user_id)
);
CREATE TABLE engagement.reviews (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  booking_id uuid NOT NULL,
  user_id uuid NOT NULL,
  rating smallint NOT NULL,
  body text,
  status text NOT NULL,
  PRIMARY KEY (organization_id,id),
  UNIQUE (organization_id,booking_id),
  CHECK (rating BETWEEN 1 AND 5)
);
CREATE TABLE engagement.review_media (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  review_id uuid NOT NULL,
  file_id uuid NOT NULL,
  PRIMARY KEY (organization_id,id)
);
CREATE TABLE engagement.review_responses (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  review_id uuid NOT NULL,
  author_id uuid NOT NULL,
  body text NOT NULL,
  created_at timestamptz NOT NULL,
  PRIMARY KEY (organization_id,id)
);
CREATE TABLE engagement.review_history (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  review_id uuid NOT NULL,
  rating smallint NOT NULL,
  body text,
  changed_at timestamptz NOT NULL,
  PRIMARY KEY (organization_id,id),
  CHECK (rating BETWEEN 1 AND 5)
);
CREATE TABLE engagement.promotions (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  title text NOT NULL,
  kind text NOT NULL,
  starts_at timestamptz NOT NULL,
  ends_at timestamptz NOT NULL,
  status text NOT NULL,
  banner_file_id uuid,
  PRIMARY KEY (organization_id,id),
  CHECK (ends_at > starts_at)
);
CREATE TABLE engagement.coupons (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  promotion_id uuid NOT NULL,
  code text NOT NULL,
  discount_bps integer NOT NULL,
  usage_limit integer NOT NULL,
  PRIMARY KEY (organization_id,id),
  UNIQUE (organization_id,code),
  CHECK (discount_bps BETWEEN 0 AND 10000),
  CHECK (usage_limit > 0)
);
CREATE TABLE engagement.coupon_redemptions (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  coupon_id uuid NOT NULL,
  booking_id uuid NOT NULL,
  user_id uuid NOT NULL,
  discount_minor bigint NOT NULL,
  PRIMARY KEY (organization_id,id),
  UNIQUE (organization_id,coupon_id,booking_id),
  CHECK (discount_minor >= 0)
);
CREATE TABLE engagement.referral_codes (
  id uuid NOT NULL,
  user_id uuid NOT NULL,
  code text NOT NULL,
  PRIMARY KEY (id),
  UNIQUE (user_id),
  UNIQUE (code)
);
CREATE TABLE engagement.referrals (
  id uuid NOT NULL,
  code_id uuid NOT NULL,
  referred_user_id uuid NOT NULL,
  status text NOT NULL,
  PRIMARY KEY (id),
  UNIQUE (referred_user_id)
);
CREATE TABLE engagement.referral_rewards (
  id uuid NOT NULL,
  referral_id uuid NOT NULL,
  beneficiary_id uuid NOT NULL,
  amount_minor bigint NOT NULL,
  status text NOT NULL,
  PRIMARY KEY (id),
  UNIQUE (referral_id,beneficiary_id),
  CHECK (amount_minor >= 0)
);
CREATE TABLE engagement.blocked_users (
  id uuid NOT NULL,
  user_id uuid NOT NULL,
  blocked_user_id uuid NOT NULL,
  PRIMARY KEY (id),
  UNIQUE (user_id,blocked_user_id),
  CHECK (user_id <> blocked_user_id)
);
CREATE TABLE communication.notifications (
  id uuid NOT NULL,
  user_id uuid NOT NULL,
  event_type text NOT NULL,
  title text NOT NULL,
  body text NOT NULL,
  created_at timestamptz NOT NULL,
  read_at timestamptz,
  PRIMARY KEY (id)
);
CREATE TABLE communication.preferences (
  id uuid NOT NULL,
  user_id uuid NOT NULL,
  channel text NOT NULL,
  event_type text NOT NULL,
  enabled boolean NOT NULL,
  PRIMARY KEY (id),
  UNIQUE (user_id,channel,event_type)
);
CREATE TABLE communication.push_tokens (
  id uuid NOT NULL,
  user_id uuid NOT NULL,
  token_ciphertext bytea NOT NULL,
  token_digest text NOT NULL,
  platform text NOT NULL,
  PRIMARY KEY (id),
  UNIQUE (token_digest)
);
CREATE TABLE communication.announcements (
  id uuid NOT NULL,
  title text NOT NULL,
  body text NOT NULL,
  starts_at timestamptz NOT NULL,
  ends_at timestamptz NOT NULL,
  PRIMARY KEY (id),
  CHECK (ends_at > starts_at)
);
CREATE TABLE communication.templates (
  id uuid NOT NULL,
  code text NOT NULL,
  channel text NOT NULL,
  PRIMARY KEY (id),
  UNIQUE (code)
);
CREATE TABLE communication.template_versions (
  id uuid NOT NULL,
  template_id uuid NOT NULL,
  version integer NOT NULL,
  subject text,
  body text NOT NULL,
  PRIMARY KEY (id),
  UNIQUE (template_id,version),
  CHECK (version > 0)
);
CREATE TABLE communication.deliveries (
  id uuid NOT NULL,
  notification_id uuid NOT NULL,
  channel text NOT NULL,
  status text NOT NULL,
  provider_ref text,
  sent_at timestamptz,
  PRIMARY KEY (id)
);
CREATE TABLE communication.delivery_attempts (
  id uuid NOT NULL,
  delivery_id uuid NOT NULL,
  attempt_no integer NOT NULL,
  outcome text NOT NULL,
  attempted_at timestamptz NOT NULL,
  PRIMARY KEY (id),
  UNIQUE (delivery_id,attempt_no),
  CHECK (attempt_no > 0)
);
CREATE TABLE compliance.legal_documents (
  id uuid NOT NULL,
  kind text NOT NULL,
  version text NOT NULL,
  file_id uuid NOT NULL,
  effective_at timestamptz NOT NULL,
  PRIMARY KEY (id),
  UNIQUE (kind,version)
);
CREATE TABLE compliance.terms_acceptances (
  id uuid NOT NULL,
  user_id uuid NOT NULL,
  document_id uuid NOT NULL,
  accepted_at timestamptz NOT NULL,
  PRIMARY KEY (id),
  UNIQUE (user_id,document_id)
);
CREATE TABLE compliance.consents (
  id uuid NOT NULL,
  user_id uuid NOT NULL,
  purpose text NOT NULL,
  granted_at timestamptz NOT NULL,
  withdrawn_at timestamptz,
  PRIMARY KEY (id)
);
CREATE TABLE compliance.privacy_requests (
  id uuid NOT NULL,
  user_id uuid NOT NULL,
  kind text NOT NULL,
  status text NOT NULL,
  requested_at timestamptz NOT NULL,
  PRIMARY KEY (id)
);
CREATE TABLE compliance.export_requests (
  id uuid NOT NULL,
  request_id uuid NOT NULL,
  file_id uuid,
  expires_at timestamptz,
  PRIMARY KEY (id),
  UNIQUE (request_id)
);
CREATE TABLE compliance.deletion_requests (
  id uuid NOT NULL,
  request_id uuid NOT NULL,
  scheduled_at timestamptz,
  completed_at timestamptz,
  PRIMARY KEY (id),
  UNIQUE (request_id)
);
CREATE TABLE compliance.content_reports (
  id uuid NOT NULL,
  reporter_id uuid NOT NULL,
  review_org_id uuid,
  review_id uuid,
  reason text NOT NULL,
  status text NOT NULL,
  PRIMARY KEY (id),
  CHECK (num_nonnulls(review_org_id,review_id) IN (0,2))
);
CREATE TABLE compliance.moderation_cases (
  id uuid NOT NULL,
  report_id uuid NOT NULL,
  assigned_to uuid,
  status text NOT NULL,
  resolution text,
  PRIMARY KEY (id)
);
CREATE TABLE compliance.grievances (
  id uuid NOT NULL,
  user_id uuid NOT NULL,
  subject text NOT NULL,
  body text NOT NULL,
  status text NOT NULL,
  created_at timestamptz NOT NULL,
  PRIMARY KEY (id)
);
CREATE TABLE compliance.legal_holds (
  id uuid NOT NULL,
  user_id uuid NOT NULL,
  reason text NOT NULL,
  placed_at timestamptz NOT NULL,
  released_at timestamptz,
  PRIMARY KEY (id)
);
CREATE TABLE compliance.retention_policies (
  id uuid NOT NULL,
  record_category text NOT NULL,
  version integer NOT NULL,
  retention_days integer NOT NULL,
  effective_at timestamptz NOT NULL,
  PRIMARY KEY (id),
  UNIQUE (record_category,version),
  CHECK (version > 0),
  CHECK (retention_days >= 0)
);
CREATE TABLE compliance.security_incidents (
  id uuid NOT NULL,
  severity text NOT NULL,
  summary text NOT NULL,
  status text NOT NULL,
  opened_at timestamptz NOT NULL,
  PRIMARY KEY (id)
);
CREATE TABLE compliance.guardian_consents (
  id uuid NOT NULL,
  player_id uuid NOT NULL,
  guardian_id uuid NOT NULL,
  granted_at timestamptz NOT NULL,
  withdrawn_at timestamptz,
  PRIMARY KEY (id)
);
CREATE TABLE operations.files (
  id uuid NOT NULL,
  owner_id uuid NOT NULL,
  object_key text NOT NULL,
  mime_type text NOT NULL,
  size_bytes bigint NOT NULL,
  scan_status text NOT NULL,
  checksum text NOT NULL,
  PRIMARY KEY (id),
  UNIQUE (object_key),
  CHECK (size_bytes >= 0)
);
CREATE TABLE operations.upload_intents (
  id uuid NOT NULL,
  file_id uuid NOT NULL,
  expires_at timestamptz NOT NULL,
  completed_at timestamptz,
  PRIMARY KEY (id),
  UNIQUE (file_id)
);
CREATE TABLE operations.file_scan_events (
  id uuid NOT NULL,
  file_id uuid NOT NULL,
  outcome text NOT NULL,
  scanned_at timestamptz NOT NULL,
  PRIMARY KEY (id)
);
CREATE TABLE operations.report_jobs (
  id uuid NOT NULL,
  requested_by uuid NOT NULL,
  report_type text NOT NULL,
  status text NOT NULL,
  file_id uuid,
  PRIMARY KEY (id)
);
CREATE TABLE operations.jobs (
  id uuid NOT NULL,
  job_type text NOT NULL,
  idempotency_key text NOT NULL,
  status text NOT NULL,
  scheduled_at timestamptz NOT NULL,
  PRIMARY KEY (id),
  UNIQUE (idempotency_key)
);
CREATE TABLE operations.job_attempts (
  id uuid NOT NULL,
  job_id uuid NOT NULL,
  attempt_no integer NOT NULL,
  outcome text NOT NULL,
  attempted_at timestamptz NOT NULL,
  PRIMARY KEY (id),
  UNIQUE (job_id,attempt_no),
  CHECK (attempt_no > 0)
);
CREATE TABLE operations.outbox_events (
  id uuid NOT NULL,
  event_type text NOT NULL,
  aggregate_id uuid NOT NULL,
  payload jsonb NOT NULL,
  created_at timestamptz NOT NULL,
  published_at timestamptz,
  PRIMARY KEY (id)
);
CREATE TABLE operations.dead_letter_events (
  id uuid NOT NULL,
  event_id uuid NOT NULL,
  error_code text NOT NULL,
  failed_at timestamptz NOT NULL,
  PRIMARY KEY (id)
);
CREATE TABLE operations.webhook_events (
  id uuid NOT NULL,
  provider text NOT NULL,
  event_key text NOT NULL,
  payload jsonb NOT NULL,
  received_at timestamptz NOT NULL,
  status text NOT NULL,
  PRIMARY KEY (id),
  UNIQUE (provider,event_key)
);
CREATE TABLE operations.idempotency_keys (
  id uuid NOT NULL,
  user_id uuid NOT NULL,
  operation text NOT NULL,
  request_key text NOT NULL,
  payload_digest text NOT NULL,
  response_code integer,
  response_body jsonb,
  expires_at timestamptz NOT NULL,
  PRIMARY KEY (id),
  UNIQUE (user_id,operation,request_key),
  CHECK (response_code >= 0)
);
CREATE TABLE operations.feature_flags (
  id uuid NOT NULL,
  code text NOT NULL,
  enabled boolean NOT NULL,
  PRIMARY KEY (id),
  UNIQUE (code)
);
CREATE TABLE operations.system_settings (
  id uuid NOT NULL,
  key text NOT NULL,
  value jsonb NOT NULL,
  version integer NOT NULL,
  PRIMARY KEY (id),
  UNIQUE (key),
  CHECK (version > 0)
);
CREATE TABLE operations.audit_logs (
  id uuid NOT NULL,
  actor_id uuid,
  action text NOT NULL,
  target_type text NOT NULL,
  target_id uuid,
  occurred_at timestamptz NOT NULL,
  PRIMARY KEY (id)
);
CREATE TABLE operations.security_events (
  id uuid NOT NULL,
  user_id uuid,
  event_type text NOT NULL,
  severity text NOT NULL,
  occurred_at timestamptz NOT NULL,
  PRIMARY KEY (id)
);
CREATE TABLE iam.user_profiles (
  id uuid NOT NULL,
  user_id uuid NOT NULL,
  avatar_file_id uuid,
  bio text,
  PRIMARY KEY (id),
  UNIQUE (user_id)
);
CREATE TABLE venue.ground_contacts (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  ground_id uuid NOT NULL,
  contact_name text NOT NULL,
  phone text NOT NULL,
  PRIMARY KEY (organization_id,id)
);
CREATE TABLE reservation.booking_events (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  booking_id uuid NOT NULL,
  event_type text NOT NULL,
  occurred_at timestamptz NOT NULL,
  PRIMARY KEY (organization_id,id)
);
CREATE TABLE finance.payment_allocations (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  payment_id uuid NOT NULL,
  order_id uuid NOT NULL,
  amount_minor bigint NOT NULL,
  PRIMARY KEY (organization_id,id),
  UNIQUE (organization_id,payment_id,order_id),
  CHECK (amount_minor >= 0)
);
CREATE TABLE cricket.match_status_history (
  id uuid NOT NULL,
  organization_id uuid NOT NULL,
  match_id uuid NOT NULL,
  status text NOT NULL,
  changed_at timestamptz NOT NULL,
  PRIMARY KEY (organization_id,id)
);
CREATE TABLE compliance.deletion_actions (
  id uuid NOT NULL,
  request_id uuid NOT NULL,
  record_category text NOT NULL,
  outcome text NOT NULL,
  executed_at timestamptz NOT NULL,
  PRIMARY KEY (id)
);
CREATE TABLE operations.file_access_events (
  id uuid NOT NULL,
  file_id uuid NOT NULL,
  user_id uuid NOT NULL,
  action text NOT NULL,
  occurred_at timestamptz NOT NULL,
  PRIMARY KEY (id)
);
ALTER TABLE iam.role_permissions ADD FOREIGN KEY (role_id) REFERENCES iam.roles (id);
ALTER TABLE iam.role_permissions ADD FOREIGN KEY (permission_id) REFERENCES iam.permissions (id);
ALTER TABLE iam.user_roles ADD FOREIGN KEY (user_id) REFERENCES iam.users (id);
ALTER TABLE iam.user_roles ADD FOREIGN KEY (role_id) REFERENCES iam.roles (id);
ALTER TABLE iam.sessions ADD FOREIGN KEY (user_id) REFERENCES iam.users (id);
ALTER TABLE iam.devices ADD FOREIGN KEY (user_id) REFERENCES iam.users (id);
ALTER TABLE iam.login_events ADD FOREIGN KEY (user_id) REFERENCES iam.users (id);
ALTER TABLE iam.mfa_challenges ADD FOREIGN KEY (user_id) REFERENCES iam.users (id);
ALTER TABLE iam.user_preferences ADD FOREIGN KEY (user_id) REFERENCES iam.users (id);
ALTER TABLE iam.account_status_history ADD FOREIGN KEY (user_id) REFERENCES iam.users (id);
ALTER TABLE iam.refresh_tokens ADD FOREIGN KEY (session_id) REFERENCES iam.sessions (id);
ALTER TABLE master.states ADD FOREIGN KEY (country_id) REFERENCES master.countries (id);
ALTER TABLE master.cities ADD FOREIGN KEY (state_id) REFERENCES master.states (id);
ALTER TABLE organization.settings ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE organization.members ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE organization.members ADD FOREIGN KEY (user_id) REFERENCES iam.users (id);
ALTER TABLE organization.member_roles ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE organization.member_roles ADD FOREIGN KEY (organization_id,member_id) REFERENCES organization.members (organization_id,id);
ALTER TABLE organization.member_roles ADD FOREIGN KEY (role_id) REFERENCES iam.roles (id);
ALTER TABLE organization.invitations ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE organization.verification_requests ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE organization.verification_requests ADD FOREIGN KEY (submitted_by) REFERENCES iam.users (id);
ALTER TABLE organization.verification_documents ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE organization.verification_documents ADD FOREIGN KEY (organization_id,request_id) REFERENCES organization.verification_requests (organization_id,id);
ALTER TABLE organization.verification_documents ADD FOREIGN KEY (document_type_id) REFERENCES master.document_types (id);
ALTER TABLE organization.verification_documents ADD FOREIGN KEY (file_id) REFERENCES operations.files (id);
ALTER TABLE organization.ground_assignments ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE organization.ground_assignments ADD FOREIGN KEY (organization_id,member_id) REFERENCES organization.members (organization_id,id);
ALTER TABLE organization.ground_assignments ADD FOREIGN KEY (organization_id,ground_id) REFERENCES venue.grounds (organization_id,id);
ALTER TABLE organization.ownership_transfers ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE organization.ownership_transfers ADD FOREIGN KEY (from_user_id) REFERENCES iam.users (id);
ALTER TABLE organization.ownership_transfers ADD FOREIGN KEY (to_user_id) REFERENCES iam.users (id);
ALTER TABLE organization.status_history ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE organization.status_history ADD FOREIGN KEY (changed_by) REFERENCES iam.users (id);
ALTER TABLE organization.contacts ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE organization.addresses ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE organization.addresses ADD FOREIGN KEY (city_id) REFERENCES master.cities (id);
ALTER TABLE venue.ground_addresses ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE venue.ground_addresses ADD FOREIGN KEY (organization_id,ground_id) REFERENCES venue.grounds (organization_id,id);
ALTER TABLE venue.ground_addresses ADD FOREIGN KEY (city_id) REFERENCES master.cities (id);
ALTER TABLE venue.ground_facilities ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE venue.ground_facilities ADD FOREIGN KEY (organization_id,ground_id) REFERENCES venue.grounds (organization_id,id);
ALTER TABLE venue.ground_facilities ADD FOREIGN KEY (facility_type_id) REFERENCES master.facility_types (id);
ALTER TABLE venue.ground_media ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE venue.ground_media ADD FOREIGN KEY (organization_id,ground_id) REFERENCES venue.grounds (organization_id,id);
ALTER TABLE venue.ground_media ADD FOREIGN KEY (file_id) REFERENCES operations.files (id);
ALTER TABLE venue.area_ball_types ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE venue.area_ball_types ADD FOREIGN KEY (organization_id,area_id) REFERENCES venue.playing_areas (organization_id,id);
ALTER TABLE venue.area_ball_types ADD FOREIGN KEY (ball_type_id) REFERENCES master.ball_types (id);
ALTER TABLE venue.area_match_formats ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE venue.area_match_formats ADD FOREIGN KEY (organization_id,area_id) REFERENCES venue.playing_areas (organization_id,id);
ALTER TABLE venue.area_match_formats ADD FOREIGN KEY (format_id) REFERENCES master.match_formats (id);
ALTER TABLE venue.area_surfaces ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE venue.area_surfaces ADD FOREIGN KEY (organization_id,area_id) REFERENCES venue.playing_areas (organization_id,id);
ALTER TABLE venue.area_surfaces ADD FOREIGN KEY (surface_id) REFERENCES master.surface_types (id);
ALTER TABLE venue.operating_hours ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE venue.operating_hours ADD FOREIGN KEY (organization_id,area_id) REFERENCES venue.playing_areas (organization_id,id);
ALTER TABLE venue.special_hours ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE venue.special_hours ADD FOREIGN KEY (organization_id,area_id) REFERENCES venue.playing_areas (organization_id,id);
ALTER TABLE venue.price_rules ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE venue.price_rules ADD FOREIGN KEY (organization_id,area_id) REFERENCES venue.playing_areas (organization_id,id);
ALTER TABLE venue.booking_policies ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE venue.booking_policies ADD FOREIGN KEY (organization_id,ground_id) REFERENCES venue.grounds (organization_id,id);
ALTER TABLE venue.cancellation_rules ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE venue.cancellation_rules ADD FOREIGN KEY (organization_id,policy_id) REFERENCES venue.booking_policies (organization_id,id);
ALTER TABLE venue.ground_verifications ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE venue.ground_verifications ADD FOREIGN KEY (organization_id,ground_id) REFERENCES venue.grounds (organization_id,id);
ALTER TABLE venue.ground_verifications ADD FOREIGN KEY (reviewer_id) REFERENCES iam.users (id);
ALTER TABLE venue.ground_status_history ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE venue.ground_status_history ADD FOREIGN KEY (organization_id,ground_id) REFERENCES venue.grounds (organization_id,id);
ALTER TABLE venue.resource_mapping_history ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE venue.resource_mapping_history ADD FOREIGN KEY (organization_id,area_id) REFERENCES venue.playing_areas (organization_id,id);
ALTER TABLE venue.resource_mapping_history ADD FOREIGN KEY (organization_id,resource_id) REFERENCES venue.inventory_resources (organization_id,id);
ALTER TABLE reservation.quotes ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE reservation.quotes ADD FOREIGN KEY (organization_id,area_id) REFERENCES venue.playing_areas (organization_id,id);
ALTER TABLE reservation.quotes ADD FOREIGN KEY (user_id) REFERENCES iam.users (id);
ALTER TABLE reservation.quote_lines ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE reservation.quote_lines ADD FOREIGN KEY (organization_id,quote_id) REFERENCES reservation.quotes (organization_id,id);
ALTER TABLE reservation.holds ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE reservation.holds ADD FOREIGN KEY (organization_id,quote_id) REFERENCES reservation.quotes (organization_id,id);
ALTER TABLE reservation.holds ADD FOREIGN KEY (organization_id,session_id) REFERENCES reservation.match_sessions (organization_id,id);
ALTER TABLE reservation.bookings ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE reservation.bookings ADD FOREIGN KEY (organization_id,session_id) REFERENCES reservation.match_sessions (organization_id,id);
ALTER TABLE reservation.bookings ADD FOREIGN KEY (user_id) REFERENCES iam.users (id);
ALTER TABLE reservation.bookings ADD FOREIGN KEY (organization_id,quote_id) REFERENCES reservation.quotes (organization_id,id);
ALTER TABLE reservation.booking_status_history ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE reservation.booking_status_history ADD FOREIGN KEY (organization_id,booking_id) REFERENCES reservation.bookings (organization_id,id);
ALTER TABLE reservation.booking_status_history ADD FOREIGN KEY (actor_id) REFERENCES iam.users (id);
ALTER TABLE reservation.booking_price_snapshots ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE reservation.booking_price_snapshots ADD FOREIGN KEY (organization_id,booking_id) REFERENCES reservation.bookings (organization_id,id);
ALTER TABLE reservation.cancellation_quotes ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE reservation.cancellation_quotes ADD FOREIGN KEY (organization_id,booking_id) REFERENCES reservation.bookings (organization_id,id);
ALTER TABLE reservation.cancellations ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE reservation.cancellations ADD FOREIGN KEY (organization_id,booking_id) REFERENCES reservation.bookings (organization_id,id);
ALTER TABLE reservation.cancellations ADD FOREIGN KEY (reason_id) REFERENCES master.cancellation_reasons (id);
ALTER TABLE reservation.reschedule_quotes ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE reservation.reschedule_quotes ADD FOREIGN KEY (organization_id,booking_id) REFERENCES reservation.bookings (organization_id,id);
ALTER TABLE reservation.reschedule_quotes ADD FOREIGN KEY (organization_id,target_quote_id) REFERENCES reservation.quotes (organization_id,id);
ALTER TABLE reservation.reschedules ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE reservation.reschedules ADD FOREIGN KEY (organization_id,booking_id) REFERENCES reservation.bookings (organization_id,id);
ALTER TABLE reservation.reschedules ADD FOREIGN KEY (organization_id,old_session_id) REFERENCES reservation.match_sessions (organization_id,id);
ALTER TABLE reservation.reschedules ADD FOREIGN KEY (organization_id,new_session_id) REFERENCES reservation.match_sessions (organization_id,id);
ALTER TABLE reservation.checkin_tokens ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE reservation.checkin_tokens ADD FOREIGN KEY (organization_id,booking_id) REFERENCES reservation.bookings (organization_id,id);
ALTER TABLE reservation.checkins ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE reservation.checkins ADD FOREIGN KEY (organization_id,booking_id) REFERENCES reservation.bookings (organization_id,id);
ALTER TABLE reservation.checkins ADD FOREIGN KEY (staff_id) REFERENCES iam.users (id);
ALTER TABLE reservation.booking_notes ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE reservation.booking_notes ADD FOREIGN KEY (organization_id,booking_id) REFERENCES reservation.bookings (organization_id,id);
ALTER TABLE reservation.booking_notes ADD FOREIGN KEY (author_id) REFERENCES iam.users (id);
ALTER TABLE reservation.maintenance_blocks ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE reservation.maintenance_blocks ADD FOREIGN KEY (organization_id,resource_id) REFERENCES venue.inventory_resources (organization_id,id);
ALTER TABLE reservation.manual_booking_details ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE reservation.manual_booking_details ADD FOREIGN KEY (organization_id,booking_id) REFERENCES reservation.bookings (organization_id,id);
ALTER TABLE reservation.manual_booking_details ADD FOREIGN KEY (staff_id) REFERENCES iam.users (id);
ALTER TABLE reservation.booking_participants ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE reservation.booking_participants ADD FOREIGN KEY (organization_id,booking_id) REFERENCES reservation.bookings (organization_id,id);
ALTER TABLE reservation.booking_participants ADD FOREIGN KEY (user_id) REFERENCES iam.users (id);
ALTER TABLE reservation.hold_events ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE reservation.hold_events ADD FOREIGN KEY (organization_id,hold_id) REFERENCES reservation.holds (organization_id,id);
ALTER TABLE finance.payment_orders ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE finance.payment_orders ADD FOREIGN KEY (organization_id,booking_id) REFERENCES reservation.bookings (organization_id,id);
ALTER TABLE finance.payment_orders ADD FOREIGN KEY (organization_id,registration_id) REFERENCES tournament.registrations (organization_id,id);
ALTER TABLE finance.payment_attempts ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE finance.payment_attempts ADD FOREIGN KEY (organization_id,order_id) REFERENCES finance.payment_orders (organization_id,id);
ALTER TABLE finance.payment_events ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE finance.payment_events ADD FOREIGN KEY (organization_id,payment_id) REFERENCES finance.payments (organization_id,id);
ALTER TABLE finance.refund_requests ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE finance.refund_requests ADD FOREIGN KEY (organization_id,payment_id) REFERENCES finance.payments (organization_id,id);
ALTER TABLE finance.refund_requests ADD FOREIGN KEY (requested_by) REFERENCES iam.users (id);
ALTER TABLE finance.refund_events ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE finance.refund_events ADD FOREIGN KEY (organization_id,refund_id) REFERENCES finance.refunds (organization_id,id);
ALTER TABLE finance.accounts ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE finance.commission_rules ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE finance.commissions ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE finance.commissions ADD FOREIGN KEY (organization_id,booking_id) REFERENCES reservation.bookings (organization_id,id);
ALTER TABLE finance.commissions ADD FOREIGN KEY (organization_id,rule_id) REFERENCES finance.commission_rules (organization_id,id);
ALTER TABLE finance.tax_lines ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE finance.tax_lines ADD FOREIGN KEY (organization_id,booking_id) REFERENCES reservation.bookings (organization_id,id);
ALTER TABLE finance.tax_lines ADD FOREIGN KEY (tax_category_id) REFERENCES master.tax_categories (id);
ALTER TABLE finance.invoices ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE finance.invoices ADD FOREIGN KEY (organization_id,booking_id) REFERENCES reservation.bookings (organization_id,id);
ALTER TABLE finance.invoice_lines ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE finance.invoice_lines ADD FOREIGN KEY (organization_id,invoice_id) REFERENCES finance.invoices (organization_id,id);
ALTER TABLE finance.credit_notes ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE finance.credit_notes ADD FOREIGN KEY (organization_id,invoice_id) REFERENCES finance.invoices (organization_id,id);
ALTER TABLE finance.credit_notes ADD FOREIGN KEY (organization_id,refund_id) REFERENCES finance.refunds (organization_id,id);
ALTER TABLE finance.payout_accounts ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE finance.payout_account_changes ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE finance.payout_account_changes ADD FOREIGN KEY (organization_id,account_id) REFERENCES finance.payout_accounts (organization_id,id);
ALTER TABLE finance.payout_account_changes ADD FOREIGN KEY (requested_by) REFERENCES iam.users (id);
ALTER TABLE finance.settlements ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE finance.settlements ADD FOREIGN KEY (organization_id,account_id) REFERENCES finance.payout_accounts (organization_id,id);
ALTER TABLE finance.settlement_lines ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE finance.settlement_lines ADD FOREIGN KEY (organization_id,settlement_id) REFERENCES finance.settlements (organization_id,id);
ALTER TABLE finance.settlement_lines ADD FOREIGN KEY (organization_id,payment_id) REFERENCES finance.payments (organization_id,id);
ALTER TABLE finance.payouts ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE finance.payouts ADD FOREIGN KEY (organization_id,settlement_id) REFERENCES finance.settlements (organization_id,id);
ALTER TABLE finance.reconciliation_runs ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE finance.reconciliation_items ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE finance.reconciliation_items ADD FOREIGN KEY (organization_id,run_id) REFERENCES finance.reconciliation_runs (organization_id,id);
ALTER TABLE finance.approvals ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE finance.approvals ADD FOREIGN KEY (organization_id,refund_request_id) REFERENCES finance.refund_requests (organization_id,id);
ALTER TABLE finance.approvals ADD FOREIGN KEY (organization_id,payout_change_id) REFERENCES finance.payout_account_changes (organization_id,id);
ALTER TABLE finance.approvals ADD FOREIGN KEY (organization_id,settlement_id) REFERENCES finance.settlements (organization_id,id);
ALTER TABLE finance.approvals ADD FOREIGN KEY (maker_id) REFERENCES iam.users (id);
ALTER TABLE finance.approvals ADD FOREIGN KEY (checker_id) REFERENCES iam.users (id);
ALTER TABLE cricket.players ADD FOREIGN KEY (user_id) REFERENCES iam.users (id);
ALTER TABLE cricket.teams ADD FOREIGN KEY (captain_id) REFERENCES cricket.players (id);
ALTER TABLE cricket.team_members ADD FOREIGN KEY (team_id) REFERENCES cricket.teams (id);
ALTER TABLE cricket.team_members ADD FOREIGN KEY (player_id) REFERENCES cricket.players (id);
ALTER TABLE cricket.team_invitations ADD FOREIGN KEY (team_id) REFERENCES cricket.teams (id);
ALTER TABLE cricket.team_invitations ADD FOREIGN KEY (user_id) REFERENCES iam.users (id);
ALTER TABLE cricket.team_join_requests ADD FOREIGN KEY (team_id) REFERENCES cricket.teams (id);
ALTER TABLE cricket.team_join_requests ADD FOREIGN KEY (player_id) REFERENCES cricket.players (id);
ALTER TABLE cricket.captain_transfers ADD FOREIGN KEY (team_id) REFERENCES cricket.teams (id);
ALTER TABLE cricket.captain_transfers ADD FOREIGN KEY (from_player_id) REFERENCES cricket.players (id);
ALTER TABLE cricket.captain_transfers ADD FOREIGN KEY (to_player_id) REFERENCES cricket.players (id);
ALTER TABLE cricket.opponent_requests ADD FOREIGN KEY (team_id) REFERENCES cricket.teams (id);
ALTER TABLE cricket.opponent_requests ADD FOREIGN KEY (city_id) REFERENCES master.cities (id);
ALTER TABLE cricket.opponent_requests ADD FOREIGN KEY (ball_type_id) REFERENCES master.ball_types (id);
ALTER TABLE cricket.opponent_requests ADD FOREIGN KEY (format_id) REFERENCES master.match_formats (id);
ALTER TABLE cricket.opponent_responses ADD FOREIGN KEY (request_id) REFERENCES cricket.opponent_requests (id);
ALTER TABLE cricket.opponent_responses ADD FOREIGN KEY (team_id) REFERENCES cricket.teams (id);
ALTER TABLE cricket.matches ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE cricket.matches ADD FOREIGN KEY (organization_id,session_id) REFERENCES reservation.match_sessions (organization_id,id);
ALTER TABLE cricket.matches ADD FOREIGN KEY (team_a_id) REFERENCES cricket.teams (id);
ALTER TABLE cricket.matches ADD FOREIGN KEY (team_b_id) REFERENCES cricket.teams (id);
ALTER TABLE cricket.matches ADD FOREIGN KEY (format_id) REFERENCES master.match_formats (id);
ALTER TABLE cricket.match_players ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE cricket.match_players ADD FOREIGN KEY (organization_id,match_id) REFERENCES cricket.matches (organization_id,id);
ALTER TABLE cricket.match_players ADD FOREIGN KEY (player_id) REFERENCES cricket.players (id);
ALTER TABLE cricket.match_players ADD FOREIGN KEY (team_id) REFERENCES cricket.teams (id);
ALTER TABLE cricket.match_officials ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE cricket.match_officials ADD FOREIGN KEY (organization_id,match_id) REFERENCES cricket.matches (organization_id,id);
ALTER TABLE cricket.match_officials ADD FOREIGN KEY (user_id) REFERENCES iam.users (id);
ALTER TABLE cricket.tosses ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE cricket.tosses ADD FOREIGN KEY (organization_id,match_id) REFERENCES cricket.matches (organization_id,id);
ALTER TABLE cricket.tosses ADD FOREIGN KEY (winning_team_id) REFERENCES cricket.teams (id);
ALTER TABLE cricket.innings ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE cricket.innings ADD FOREIGN KEY (organization_id,match_id) REFERENCES cricket.matches (organization_id,id);
ALTER TABLE cricket.innings ADD FOREIGN KEY (batting_team_id) REFERENCES cricket.teams (id);
ALTER TABLE cricket.deliveries ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE cricket.deliveries ADD FOREIGN KEY (organization_id,innings_id) REFERENCES cricket.innings (organization_id,id);
ALTER TABLE cricket.deliveries ADD FOREIGN KEY (batter_id) REFERENCES cricket.players (id);
ALTER TABLE cricket.deliveries ADD FOREIGN KEY (bowler_id) REFERENCES cricket.players (id);
ALTER TABLE cricket.wickets ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE cricket.wickets ADD FOREIGN KEY (organization_id,delivery_id) REFERENCES cricket.deliveries (organization_id,id);
ALTER TABLE cricket.wickets ADD FOREIGN KEY (player_id) REFERENCES cricket.players (id);
ALTER TABLE cricket.scoring_corrections ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE cricket.scoring_corrections ADD FOREIGN KEY (organization_id,delivery_id) REFERENCES cricket.deliveries (organization_id,id);
ALTER TABLE cricket.scoring_corrections ADD FOREIGN KEY (actor_id) REFERENCES iam.users (id);
ALTER TABLE cricket.match_results ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE cricket.match_results ADD FOREIGN KEY (organization_id,match_id) REFERENCES cricket.matches (organization_id,id);
ALTER TABLE cricket.match_results ADD FOREIGN KEY (winning_team_id) REFERENCES cricket.teams (id);
ALTER TABLE cricket.player_statistics ADD FOREIGN KEY (player_id) REFERENCES cricket.players (id);
ALTER TABLE cricket.player_statistics ADD FOREIGN KEY (format_id) REFERENCES master.match_formats (id);
ALTER TABLE cricket.team_statistics ADD FOREIGN KEY (team_id) REFERENCES cricket.teams (id);
ALTER TABLE cricket.team_statistics ADD FOREIGN KEY (format_id) REFERENCES master.match_formats (id);
ALTER TABLE cricket.score_events ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE cricket.score_events ADD FOREIGN KEY (organization_id,match_id) REFERENCES cricket.matches (organization_id,id);
ALTER TABLE tournament.tournaments ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE tournament.rules ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE tournament.rules ADD FOREIGN KEY (organization_id,tournament_id) REFERENCES tournament.tournaments (organization_id,id);
ALTER TABLE tournament.venues ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE tournament.venues ADD FOREIGN KEY (organization_id,tournament_id) REFERENCES tournament.tournaments (organization_id,id);
ALTER TABLE tournament.venues ADD FOREIGN KEY (organization_id,ground_id) REFERENCES venue.grounds (organization_id,id);
ALTER TABLE tournament.registrations ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE tournament.registrations ADD FOREIGN KEY (organization_id,tournament_id) REFERENCES tournament.tournaments (organization_id,id);
ALTER TABLE tournament.registrations ADD FOREIGN KEY (team_id) REFERENCES cricket.teams (id);
ALTER TABLE tournament.registration_players ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE tournament.registration_players ADD FOREIGN KEY (organization_id,registration_id) REFERENCES tournament.registrations (organization_id,id);
ALTER TABLE tournament.registration_players ADD FOREIGN KEY (player_id) REFERENCES cricket.players (id);
ALTER TABLE tournament.stages ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE tournament.stages ADD FOREIGN KEY (organization_id,tournament_id) REFERENCES tournament.tournaments (organization_id,id);
ALTER TABLE tournament.groups ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE tournament.groups ADD FOREIGN KEY (organization_id,stage_id) REFERENCES tournament.stages (organization_id,id);
ALTER TABLE tournament.group_teams ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE tournament.group_teams ADD FOREIGN KEY (organization_id,group_id) REFERENCES tournament.groups (organization_id,id);
ALTER TABLE tournament.group_teams ADD FOREIGN KEY (organization_id,registration_id) REFERENCES tournament.registrations (organization_id,id);
ALTER TABLE tournament.fixtures ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE tournament.fixtures ADD FOREIGN KEY (organization_id,stage_id) REFERENCES tournament.stages (organization_id,id);
ALTER TABLE tournament.fixtures ADD FOREIGN KEY (team_a_id) REFERENCES cricket.teams (id);
ALTER TABLE tournament.fixtures ADD FOREIGN KEY (team_b_id) REFERENCES cricket.teams (id);
ALTER TABLE tournament.fixtures ADD FOREIGN KEY (organization_id,match_id) REFERENCES cricket.matches (organization_id,id);
ALTER TABLE tournament.fixture_reservations ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE tournament.fixture_reservations ADD FOREIGN KEY (organization_id,fixture_id) REFERENCES tournament.fixtures (organization_id,id);
ALTER TABLE tournament.fixture_reservations ADD FOREIGN KEY (organization_id,booking_id) REFERENCES reservation.bookings (organization_id,id);
ALTER TABLE tournament.standings ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE tournament.standings ADD FOREIGN KEY (organization_id,group_id) REFERENCES tournament.groups (organization_id,id);
ALTER TABLE tournament.standings ADD FOREIGN KEY (organization_id,registration_id) REFERENCES tournament.registrations (organization_id,id);
ALTER TABLE tournament.bracket_edges ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE tournament.bracket_edges ADD FOREIGN KEY (organization_id,source_fixture_id) REFERENCES tournament.fixtures (organization_id,id);
ALTER TABLE tournament.bracket_edges ADD FOREIGN KEY (organization_id,target_fixture_id) REFERENCES tournament.fixtures (organization_id,id);
ALTER TABLE tournament.officials ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE tournament.officials ADD FOREIGN KEY (organization_id,tournament_id) REFERENCES tournament.tournaments (organization_id,id);
ALTER TABLE tournament.officials ADD FOREIGN KEY (user_id) REFERENCES iam.users (id);
ALTER TABLE tournament.status_history ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE tournament.status_history ADD FOREIGN KEY (organization_id,tournament_id) REFERENCES tournament.tournaments (organization_id,id);
ALTER TABLE engagement.favourites ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE engagement.favourites ADD FOREIGN KEY (organization_id,ground_id) REFERENCES venue.grounds (organization_id,id);
ALTER TABLE engagement.favourites ADD FOREIGN KEY (user_id) REFERENCES iam.users (id);
ALTER TABLE engagement.reviews ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE engagement.reviews ADD FOREIGN KEY (organization_id,booking_id) REFERENCES reservation.bookings (organization_id,id);
ALTER TABLE engagement.reviews ADD FOREIGN KEY (user_id) REFERENCES iam.users (id);
ALTER TABLE engagement.review_media ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE engagement.review_media ADD FOREIGN KEY (organization_id,review_id) REFERENCES engagement.reviews (organization_id,id);
ALTER TABLE engagement.review_media ADD FOREIGN KEY (file_id) REFERENCES operations.files (id);
ALTER TABLE engagement.review_responses ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE engagement.review_responses ADD FOREIGN KEY (organization_id,review_id) REFERENCES engagement.reviews (organization_id,id);
ALTER TABLE engagement.review_responses ADD FOREIGN KEY (author_id) REFERENCES iam.users (id);
ALTER TABLE engagement.review_history ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE engagement.review_history ADD FOREIGN KEY (organization_id,review_id) REFERENCES engagement.reviews (organization_id,id);
ALTER TABLE engagement.promotions ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE engagement.promotions ADD FOREIGN KEY (banner_file_id) REFERENCES operations.files (id);
ALTER TABLE engagement.coupons ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE engagement.coupons ADD FOREIGN KEY (organization_id,promotion_id) REFERENCES engagement.promotions (organization_id,id);
ALTER TABLE engagement.coupon_redemptions ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE engagement.coupon_redemptions ADD FOREIGN KEY (organization_id,coupon_id) REFERENCES engagement.coupons (organization_id,id);
ALTER TABLE engagement.coupon_redemptions ADD FOREIGN KEY (organization_id,booking_id) REFERENCES reservation.bookings (organization_id,id);
ALTER TABLE engagement.coupon_redemptions ADD FOREIGN KEY (user_id) REFERENCES iam.users (id);
ALTER TABLE engagement.referral_codes ADD FOREIGN KEY (user_id) REFERENCES iam.users (id);
ALTER TABLE engagement.referrals ADD FOREIGN KEY (code_id) REFERENCES engagement.referral_codes (id);
ALTER TABLE engagement.referrals ADD FOREIGN KEY (referred_user_id) REFERENCES iam.users (id);
ALTER TABLE engagement.referral_rewards ADD FOREIGN KEY (referral_id) REFERENCES engagement.referrals (id);
ALTER TABLE engagement.referral_rewards ADD FOREIGN KEY (beneficiary_id) REFERENCES iam.users (id);
ALTER TABLE engagement.blocked_users ADD FOREIGN KEY (user_id) REFERENCES iam.users (id);
ALTER TABLE engagement.blocked_users ADD FOREIGN KEY (blocked_user_id) REFERENCES iam.users (id);
ALTER TABLE communication.notifications ADD FOREIGN KEY (user_id) REFERENCES iam.users (id);
ALTER TABLE communication.preferences ADD FOREIGN KEY (user_id) REFERENCES iam.users (id);
ALTER TABLE communication.push_tokens ADD FOREIGN KEY (user_id) REFERENCES iam.users (id);
ALTER TABLE communication.template_versions ADD FOREIGN KEY (template_id) REFERENCES communication.templates (id);
ALTER TABLE communication.deliveries ADD FOREIGN KEY (notification_id) REFERENCES communication.notifications (id);
ALTER TABLE communication.delivery_attempts ADD FOREIGN KEY (delivery_id) REFERENCES communication.deliveries (id);
ALTER TABLE compliance.legal_documents ADD FOREIGN KEY (file_id) REFERENCES operations.files (id);
ALTER TABLE compliance.terms_acceptances ADD FOREIGN KEY (user_id) REFERENCES iam.users (id);
ALTER TABLE compliance.terms_acceptances ADD FOREIGN KEY (document_id) REFERENCES compliance.legal_documents (id);
ALTER TABLE compliance.consents ADD FOREIGN KEY (user_id) REFERENCES iam.users (id);
ALTER TABLE compliance.privacy_requests ADD FOREIGN KEY (user_id) REFERENCES iam.users (id);
ALTER TABLE compliance.export_requests ADD FOREIGN KEY (request_id) REFERENCES compliance.privacy_requests (id);
ALTER TABLE compliance.export_requests ADD FOREIGN KEY (file_id) REFERENCES operations.files (id);
ALTER TABLE compliance.deletion_requests ADD FOREIGN KEY (request_id) REFERENCES compliance.privacy_requests (id);
ALTER TABLE compliance.content_reports ADD FOREIGN KEY (reporter_id) REFERENCES iam.users (id);
ALTER TABLE compliance.content_reports ADD FOREIGN KEY (review_org_id,review_id) REFERENCES engagement.reviews (organization_id,id);
ALTER TABLE compliance.moderation_cases ADD FOREIGN KEY (report_id) REFERENCES compliance.content_reports (id);
ALTER TABLE compliance.moderation_cases ADD FOREIGN KEY (assigned_to) REFERENCES iam.users (id);
ALTER TABLE compliance.grievances ADD FOREIGN KEY (user_id) REFERENCES iam.users (id);
ALTER TABLE compliance.legal_holds ADD FOREIGN KEY (user_id) REFERENCES iam.users (id);
ALTER TABLE compliance.guardian_consents ADD FOREIGN KEY (player_id) REFERENCES cricket.players (id);
ALTER TABLE compliance.guardian_consents ADD FOREIGN KEY (guardian_id) REFERENCES iam.users (id);
ALTER TABLE operations.files ADD FOREIGN KEY (owner_id) REFERENCES iam.users (id);
ALTER TABLE operations.upload_intents ADD FOREIGN KEY (file_id) REFERENCES operations.files (id);
ALTER TABLE operations.file_scan_events ADD FOREIGN KEY (file_id) REFERENCES operations.files (id);
ALTER TABLE operations.report_jobs ADD FOREIGN KEY (requested_by) REFERENCES iam.users (id);
ALTER TABLE operations.report_jobs ADD FOREIGN KEY (file_id) REFERENCES operations.files (id);
ALTER TABLE operations.job_attempts ADD FOREIGN KEY (job_id) REFERENCES operations.jobs (id);
ALTER TABLE operations.dead_letter_events ADD FOREIGN KEY (event_id) REFERENCES operations.outbox_events (id);
ALTER TABLE operations.idempotency_keys ADD FOREIGN KEY (user_id) REFERENCES iam.users (id);
ALTER TABLE operations.audit_logs ADD FOREIGN KEY (actor_id) REFERENCES iam.users (id);
ALTER TABLE operations.security_events ADD FOREIGN KEY (user_id) REFERENCES iam.users (id);
ALTER TABLE iam.user_profiles ADD FOREIGN KEY (user_id) REFERENCES iam.users (id);
ALTER TABLE iam.user_profiles ADD FOREIGN KEY (avatar_file_id) REFERENCES operations.files (id);
ALTER TABLE venue.ground_contacts ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE venue.ground_contacts ADD FOREIGN KEY (organization_id,ground_id) REFERENCES venue.grounds (organization_id,id);
ALTER TABLE reservation.booking_events ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE reservation.booking_events ADD FOREIGN KEY (organization_id,booking_id) REFERENCES reservation.bookings (organization_id,id);
ALTER TABLE finance.payment_allocations ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE finance.payment_allocations ADD FOREIGN KEY (organization_id,payment_id) REFERENCES finance.payments (organization_id,id);
ALTER TABLE finance.payment_allocations ADD FOREIGN KEY (organization_id,order_id) REFERENCES finance.payment_orders (organization_id,id);
ALTER TABLE cricket.match_status_history ADD FOREIGN KEY (organization_id) REFERENCES organization.organizations (id);
ALTER TABLE cricket.match_status_history ADD FOREIGN KEY (organization_id,match_id) REFERENCES cricket.matches (organization_id,id);
ALTER TABLE compliance.deletion_actions ADD FOREIGN KEY (request_id) REFERENCES compliance.deletion_requests (id);
ALTER TABLE operations.file_access_events ADD FOREIGN KEY (file_id) REFERENCES operations.files (id);
ALTER TABLE operations.file_access_events ADD FOREIGN KEY (user_id) REFERENCES iam.users (id);
CREATE INDEX ix_users_created_at ON iam.users (created_at);
CREATE INDEX ix_role_permissions_fk0 ON iam.role_permissions (role_id);
CREATE INDEX ix_role_permissions_fk1 ON iam.role_permissions (permission_id);
CREATE INDEX ix_user_roles_fk0 ON iam.user_roles (user_id);
CREATE INDEX ix_user_roles_fk1 ON iam.user_roles (role_id);
CREATE INDEX ix_sessions_fk0 ON iam.sessions (user_id);
CREATE INDEX ix_sessions_expires_at ON iam.sessions (expires_at);
CREATE INDEX ix_devices_fk0 ON iam.devices (user_id);
CREATE INDEX ix_login_events_fk0 ON iam.login_events (user_id);
CREATE INDEX ix_login_events_occurred_at ON iam.login_events (occurred_at);
CREATE INDEX ix_mfa_challenges_fk0 ON iam.mfa_challenges (user_id);
CREATE INDEX ix_mfa_challenges_expires_at ON iam.mfa_challenges (expires_at);
CREATE INDEX ix_user_preferences_fk0 ON iam.user_preferences (user_id);
CREATE INDEX ix_account_status_history_fk0 ON iam.account_status_history (user_id);
CREATE INDEX ix_refresh_tokens_fk0 ON iam.refresh_tokens (session_id);
CREATE INDEX ix_refresh_tokens_expires_at ON iam.refresh_tokens (expires_at);
CREATE INDEX ix_states_fk0 ON master.states (country_id);
CREATE INDEX ix_cities_fk0 ON master.cities (state_id);
CREATE INDEX ix_members_fk1 ON organization.members (user_id);
CREATE INDEX ix_member_roles_fk1 ON organization.member_roles (organization_id,member_id);
CREATE INDEX ix_member_roles_fk2 ON organization.member_roles (role_id);
CREATE INDEX ix_invitations_expires_at ON organization.invitations (organization_id,expires_at);
CREATE INDEX ix_verification_requests_fk1 ON organization.verification_requests (submitted_by);
CREATE INDEX ix_verification_documents_fk1 ON organization.verification_documents (organization_id,request_id);
CREATE INDEX ix_verification_documents_fk2 ON organization.verification_documents (document_type_id);
CREATE INDEX ix_verification_documents_fk3 ON organization.verification_documents (file_id);
CREATE INDEX ix_ground_assignments_fk1 ON organization.ground_assignments (organization_id,member_id);
CREATE INDEX ix_ground_assignments_fk2 ON organization.ground_assignments (organization_id,ground_id);
CREATE INDEX ix_ownership_transfers_fk1 ON organization.ownership_transfers (from_user_id);
CREATE INDEX ix_ownership_transfers_fk2 ON organization.ownership_transfers (to_user_id);
CREATE INDEX ix_status_history_fk1 ON organization.status_history (changed_by);
CREATE INDEX ix_addresses_fk1 ON organization.addresses (city_id);
CREATE INDEX ix_ground_addresses_fk1 ON venue.ground_addresses (organization_id,ground_id);
CREATE INDEX ix_ground_addresses_fk2 ON venue.ground_addresses (city_id);
CREATE INDEX ix_ground_addresses_location ON venue.ground_addresses USING gist (location);
CREATE INDEX ix_ground_facilities_fk1 ON venue.ground_facilities (organization_id,ground_id);
CREATE INDEX ix_ground_facilities_fk2 ON venue.ground_facilities (facility_type_id);
CREATE INDEX ix_ground_media_fk1 ON venue.ground_media (organization_id,ground_id);
CREATE INDEX ix_ground_media_fk2 ON venue.ground_media (file_id);
CREATE INDEX ix_area_ball_types_fk1 ON venue.area_ball_types (organization_id,area_id);
CREATE INDEX ix_area_ball_types_fk2 ON venue.area_ball_types (ball_type_id);
CREATE INDEX ix_area_match_formats_fk1 ON venue.area_match_formats (organization_id,area_id);
CREATE INDEX ix_area_match_formats_fk2 ON venue.area_match_formats (format_id);
CREATE INDEX ix_area_surfaces_fk1 ON venue.area_surfaces (organization_id,area_id);
CREATE INDEX ix_area_surfaces_fk2 ON venue.area_surfaces (surface_id);
CREATE INDEX ix_operating_hours_fk1 ON venue.operating_hours (organization_id,area_id);
CREATE INDEX ix_special_hours_fk1 ON venue.special_hours (organization_id,area_id);
CREATE INDEX ix_price_rules_fk1 ON venue.price_rules (organization_id,area_id);
CREATE INDEX ix_booking_policies_fk1 ON venue.booking_policies (organization_id,ground_id);
CREATE INDEX ix_cancellation_rules_fk1 ON venue.cancellation_rules (organization_id,policy_id);
CREATE INDEX ix_ground_verifications_fk1 ON venue.ground_verifications (organization_id,ground_id);
CREATE INDEX ix_ground_verifications_fk2 ON venue.ground_verifications (reviewer_id);
CREATE INDEX ix_ground_status_history_fk1 ON venue.ground_status_history (organization_id,ground_id);
CREATE INDEX ix_resource_mapping_history_fk1 ON venue.resource_mapping_history (organization_id,area_id);
CREATE INDEX ix_resource_mapping_history_fk2 ON venue.resource_mapping_history (organization_id,resource_id);
CREATE INDEX ix_quotes_fk1 ON reservation.quotes (organization_id,area_id);
CREATE INDEX ix_quotes_fk2 ON reservation.quotes (user_id);
CREATE INDEX ix_quotes_expires_at ON reservation.quotes (organization_id,expires_at);
CREATE INDEX ix_quote_lines_fk1 ON reservation.quote_lines (organization_id,quote_id);
CREATE INDEX ix_holds_fk1 ON reservation.holds (organization_id,quote_id);
CREATE INDEX ix_holds_fk2 ON reservation.holds (organization_id,session_id);
CREATE INDEX ix_holds_expires_at ON reservation.holds (organization_id,expires_at);
CREATE INDEX ix_bookings_fk1 ON reservation.bookings (organization_id,session_id);
CREATE INDEX ix_bookings_fk2 ON reservation.bookings (user_id);
CREATE INDEX ix_bookings_fk3 ON reservation.bookings (organization_id,quote_id);
CREATE INDEX ix_bookings_created_at ON reservation.bookings (organization_id,created_at);
CREATE INDEX ix_booking_status_history_fk1 ON reservation.booking_status_history (organization_id,booking_id);
CREATE INDEX ix_booking_status_history_fk2 ON reservation.booking_status_history (actor_id);
CREATE INDEX ix_booking_price_snapshots_fk1 ON reservation.booking_price_snapshots (organization_id,booking_id);
CREATE INDEX ix_cancellation_quotes_fk1 ON reservation.cancellation_quotes (organization_id,booking_id);
CREATE INDEX ix_cancellation_quotes_expires_at ON reservation.cancellation_quotes (organization_id,expires_at);
CREATE INDEX ix_cancellations_fk1 ON reservation.cancellations (organization_id,booking_id);
CREATE INDEX ix_cancellations_fk2 ON reservation.cancellations (reason_id);
CREATE INDEX ix_reschedule_quotes_fk1 ON reservation.reschedule_quotes (organization_id,booking_id);
CREATE INDEX ix_reschedule_quotes_fk2 ON reservation.reschedule_quotes (organization_id,target_quote_id);
CREATE INDEX ix_reschedule_quotes_expires_at ON reservation.reschedule_quotes (organization_id,expires_at);
CREATE INDEX ix_reschedules_fk1 ON reservation.reschedules (organization_id,booking_id);
CREATE INDEX ix_reschedules_fk2 ON reservation.reschedules (organization_id,old_session_id);
CREATE INDEX ix_reschedules_fk3 ON reservation.reschedules (organization_id,new_session_id);
CREATE INDEX ix_checkin_tokens_fk1 ON reservation.checkin_tokens (organization_id,booking_id);
CREATE INDEX ix_checkin_tokens_expires_at ON reservation.checkin_tokens (organization_id,expires_at);
CREATE INDEX ix_checkins_fk1 ON reservation.checkins (organization_id,booking_id);
CREATE INDEX ix_checkins_fk2 ON reservation.checkins (staff_id);
CREATE INDEX ix_booking_notes_fk1 ON reservation.booking_notes (organization_id,booking_id);
CREATE INDEX ix_booking_notes_fk2 ON reservation.booking_notes (author_id);
CREATE INDEX ix_booking_notes_created_at ON reservation.booking_notes (organization_id,created_at);
CREATE INDEX ix_maintenance_blocks_fk1 ON reservation.maintenance_blocks (organization_id,resource_id);
CREATE INDEX ix_manual_booking_details_fk1 ON reservation.manual_booking_details (organization_id,booking_id);
CREATE INDEX ix_manual_booking_details_fk2 ON reservation.manual_booking_details (staff_id);
CREATE INDEX ix_booking_participants_fk1 ON reservation.booking_participants (organization_id,booking_id);
CREATE INDEX ix_booking_participants_fk2 ON reservation.booking_participants (user_id);
CREATE INDEX ix_hold_events_fk1 ON reservation.hold_events (organization_id,hold_id);
CREATE INDEX ix_hold_events_occurred_at ON reservation.hold_events (organization_id,occurred_at);
CREATE INDEX ix_payment_orders_fk1 ON finance.payment_orders (organization_id,booking_id);
CREATE INDEX ix_payment_orders_fk2 ON finance.payment_orders (organization_id,registration_id);
CREATE INDEX ix_payment_attempts_fk1 ON finance.payment_attempts (organization_id,order_id);
CREATE INDEX ix_payment_events_fk1 ON finance.payment_events (organization_id,payment_id);
CREATE INDEX ix_payment_events_occurred_at ON finance.payment_events (organization_id,occurred_at);
CREATE INDEX ix_refund_requests_fk1 ON finance.refund_requests (organization_id,payment_id);
CREATE INDEX ix_refund_requests_fk2 ON finance.refund_requests (requested_by);
CREATE INDEX ix_refund_events_fk1 ON finance.refund_events (organization_id,refund_id);
CREATE INDEX ix_refund_events_occurred_at ON finance.refund_events (organization_id,occurred_at);
CREATE INDEX ix_commission_rules_expires_at ON finance.commission_rules (organization_id,expires_at);
CREATE INDEX ix_commissions_fk1 ON finance.commissions (organization_id,booking_id);
CREATE INDEX ix_commissions_fk2 ON finance.commissions (organization_id,rule_id);
CREATE INDEX ix_tax_lines_fk1 ON finance.tax_lines (organization_id,booking_id);
CREATE INDEX ix_tax_lines_fk2 ON finance.tax_lines (tax_category_id);
CREATE INDEX ix_invoices_fk1 ON finance.invoices (organization_id,booking_id);
CREATE INDEX ix_invoice_lines_fk1 ON finance.invoice_lines (organization_id,invoice_id);
CREATE INDEX ix_credit_notes_fk1 ON finance.credit_notes (organization_id,invoice_id);
CREATE INDEX ix_credit_notes_fk2 ON finance.credit_notes (organization_id,refund_id);
CREATE INDEX ix_payout_account_changes_fk1 ON finance.payout_account_changes (organization_id,account_id);
CREATE INDEX ix_payout_account_changes_fk2 ON finance.payout_account_changes (requested_by);
CREATE INDEX ix_settlements_fk1 ON finance.settlements (organization_id,account_id);
CREATE INDEX ix_settlement_lines_fk1 ON finance.settlement_lines (organization_id,settlement_id);
CREATE INDEX ix_settlement_lines_fk2 ON finance.settlement_lines (organization_id,payment_id);
CREATE INDEX ix_payouts_fk1 ON finance.payouts (organization_id,settlement_id);
CREATE INDEX ix_reconciliation_items_fk1 ON finance.reconciliation_items (organization_id,run_id);
CREATE INDEX ix_approvals_fk1 ON finance.approvals (organization_id,refund_request_id);
CREATE INDEX ix_approvals_fk2 ON finance.approvals (organization_id,payout_change_id);
CREATE INDEX ix_approvals_fk3 ON finance.approvals (organization_id,settlement_id);
CREATE INDEX ix_approvals_fk4 ON finance.approvals (maker_id);
CREATE INDEX ix_approvals_fk5 ON finance.approvals (checker_id);
CREATE INDEX ix_players_fk0 ON cricket.players (user_id);
CREATE INDEX ix_teams_fk0 ON cricket.teams (captain_id);
CREATE INDEX ix_team_members_fk0 ON cricket.team_members (team_id);
CREATE INDEX ix_team_members_fk1 ON cricket.team_members (player_id);
CREATE INDEX ix_team_invitations_fk0 ON cricket.team_invitations (team_id);
CREATE INDEX ix_team_invitations_fk1 ON cricket.team_invitations (user_id);
CREATE INDEX ix_team_invitations_expires_at ON cricket.team_invitations (expires_at);
CREATE INDEX ix_team_join_requests_fk0 ON cricket.team_join_requests (team_id);
CREATE INDEX ix_team_join_requests_fk1 ON cricket.team_join_requests (player_id);
CREATE INDEX ix_captain_transfers_fk0 ON cricket.captain_transfers (team_id);
CREATE INDEX ix_captain_transfers_fk1 ON cricket.captain_transfers (from_player_id);
CREATE INDEX ix_captain_transfers_fk2 ON cricket.captain_transfers (to_player_id);
CREATE INDEX ix_opponent_requests_fk0 ON cricket.opponent_requests (team_id);
CREATE INDEX ix_opponent_requests_fk1 ON cricket.opponent_requests (city_id);
CREATE INDEX ix_opponent_requests_fk2 ON cricket.opponent_requests (ball_type_id);
CREATE INDEX ix_opponent_requests_fk3 ON cricket.opponent_requests (format_id);
CREATE INDEX ix_opponent_responses_fk0 ON cricket.opponent_responses (request_id);
CREATE INDEX ix_opponent_responses_fk1 ON cricket.opponent_responses (team_id);
CREATE INDEX ix_matches_fk1 ON cricket.matches (organization_id,session_id);
CREATE INDEX ix_matches_fk2 ON cricket.matches (team_a_id);
CREATE INDEX ix_matches_fk3 ON cricket.matches (team_b_id);
CREATE INDEX ix_matches_fk4 ON cricket.matches (format_id);
CREATE INDEX ix_match_players_fk1 ON cricket.match_players (organization_id,match_id);
CREATE INDEX ix_match_players_fk2 ON cricket.match_players (player_id);
CREATE INDEX ix_match_players_fk3 ON cricket.match_players (team_id);
CREATE INDEX ix_match_officials_fk1 ON cricket.match_officials (organization_id,match_id);
CREATE INDEX ix_match_officials_fk2 ON cricket.match_officials (user_id);
CREATE INDEX ix_tosses_fk1 ON cricket.tosses (organization_id,match_id);
CREATE INDEX ix_tosses_fk2 ON cricket.tosses (winning_team_id);
CREATE INDEX ix_innings_fk1 ON cricket.innings (organization_id,match_id);
CREATE INDEX ix_innings_fk2 ON cricket.innings (batting_team_id);
CREATE INDEX ix_deliveries_fk1 ON cricket.deliveries (organization_id,innings_id);
CREATE INDEX ix_deliveries_fk2 ON cricket.deliveries (batter_id);
CREATE INDEX ix_deliveries_fk3 ON cricket.deliveries (bowler_id);
CREATE INDEX ix_wickets_fk1 ON cricket.wickets (organization_id,delivery_id);
CREATE INDEX ix_wickets_fk2 ON cricket.wickets (player_id);
CREATE INDEX ix_scoring_corrections_fk1 ON cricket.scoring_corrections (organization_id,delivery_id);
CREATE INDEX ix_scoring_corrections_fk2 ON cricket.scoring_corrections (actor_id);
CREATE INDEX ix_scoring_corrections_created_at ON cricket.scoring_corrections (organization_id,created_at);
CREATE INDEX ix_match_results_fk1 ON cricket.match_results (organization_id,match_id);
CREATE INDEX ix_match_results_fk2 ON cricket.match_results (winning_team_id);
CREATE INDEX ix_player_statistics_fk0 ON cricket.player_statistics (player_id);
CREATE INDEX ix_player_statistics_fk1 ON cricket.player_statistics (format_id);
CREATE INDEX ix_team_statistics_fk0 ON cricket.team_statistics (team_id);
CREATE INDEX ix_team_statistics_fk1 ON cricket.team_statistics (format_id);
CREATE INDEX ix_score_events_fk1 ON cricket.score_events (organization_id,match_id);
CREATE INDEX ix_score_events_occurred_at ON cricket.score_events (organization_id,occurred_at);
CREATE INDEX ix_rules_fk1 ON tournament.rules (organization_id,tournament_id);
CREATE INDEX ix_venues_fk1 ON tournament.venues (organization_id,tournament_id);
CREATE INDEX ix_venues_fk2 ON tournament.venues (organization_id,ground_id);
CREATE INDEX ix_registrations_fk1 ON tournament.registrations (organization_id,tournament_id);
CREATE INDEX ix_registrations_fk2 ON tournament.registrations (team_id);
CREATE INDEX ix_registration_players_fk1 ON tournament.registration_players (organization_id,registration_id);
CREATE INDEX ix_registration_players_fk2 ON tournament.registration_players (player_id);
CREATE INDEX ix_stages_fk1 ON tournament.stages (organization_id,tournament_id);
CREATE INDEX ix_groups_fk1 ON tournament.groups (organization_id,stage_id);
CREATE INDEX ix_group_teams_fk1 ON tournament.group_teams (organization_id,group_id);
CREATE INDEX ix_group_teams_fk2 ON tournament.group_teams (organization_id,registration_id);
CREATE INDEX ix_fixtures_fk1 ON tournament.fixtures (organization_id,stage_id);
CREATE INDEX ix_fixtures_fk2 ON tournament.fixtures (team_a_id);
CREATE INDEX ix_fixtures_fk3 ON tournament.fixtures (team_b_id);
CREATE INDEX ix_fixtures_fk4 ON tournament.fixtures (organization_id,match_id);
CREATE INDEX ix_fixtures_scheduled_at ON tournament.fixtures (organization_id,scheduled_at);
CREATE INDEX ix_fixture_reservations_fk1 ON tournament.fixture_reservations (organization_id,fixture_id);
CREATE INDEX ix_fixture_reservations_fk2 ON tournament.fixture_reservations (organization_id,booking_id);
CREATE INDEX ix_standings_fk1 ON tournament.standings (organization_id,group_id);
CREATE INDEX ix_standings_fk2 ON tournament.standings (organization_id,registration_id);
CREATE INDEX ix_bracket_edges_fk1 ON tournament.bracket_edges (organization_id,source_fixture_id);
CREATE INDEX ix_bracket_edges_fk2 ON tournament.bracket_edges (organization_id,target_fixture_id);
CREATE INDEX ix_officials_fk1 ON tournament.officials (organization_id,tournament_id);
CREATE INDEX ix_officials_fk2 ON tournament.officials (user_id);
CREATE INDEX ix_status_history_fk1 ON tournament.status_history (organization_id,tournament_id);
CREATE INDEX ix_favourites_fk1 ON engagement.favourites (organization_id,ground_id);
CREATE INDEX ix_favourites_fk2 ON engagement.favourites (user_id);
CREATE INDEX ix_reviews_fk1 ON engagement.reviews (organization_id,booking_id);
CREATE INDEX ix_reviews_fk2 ON engagement.reviews (user_id);
CREATE INDEX ix_review_media_fk1 ON engagement.review_media (organization_id,review_id);
CREATE INDEX ix_review_media_fk2 ON engagement.review_media (file_id);
CREATE INDEX ix_review_responses_fk1 ON engagement.review_responses (organization_id,review_id);
CREATE INDEX ix_review_responses_fk2 ON engagement.review_responses (author_id);
CREATE INDEX ix_review_responses_created_at ON engagement.review_responses (organization_id,created_at);
CREATE INDEX ix_review_history_fk1 ON engagement.review_history (organization_id,review_id);
CREATE INDEX ix_promotions_fk1 ON engagement.promotions (banner_file_id);
CREATE INDEX ix_coupons_fk1 ON engagement.coupons (organization_id,promotion_id);
CREATE INDEX ix_coupon_redemptions_fk1 ON engagement.coupon_redemptions (organization_id,coupon_id);
CREATE INDEX ix_coupon_redemptions_fk2 ON engagement.coupon_redemptions (organization_id,booking_id);
CREATE INDEX ix_coupon_redemptions_fk3 ON engagement.coupon_redemptions (user_id);
CREATE INDEX ix_referral_codes_fk0 ON engagement.referral_codes (user_id);
CREATE INDEX ix_referrals_fk0 ON engagement.referrals (code_id);
CREATE INDEX ix_referrals_fk1 ON engagement.referrals (referred_user_id);
CREATE INDEX ix_referral_rewards_fk0 ON engagement.referral_rewards (referral_id);
CREATE INDEX ix_referral_rewards_fk1 ON engagement.referral_rewards (beneficiary_id);
CREATE INDEX ix_blocked_users_fk0 ON engagement.blocked_users (user_id);
CREATE INDEX ix_blocked_users_fk1 ON engagement.blocked_users (blocked_user_id);
CREATE INDEX ix_notifications_fk0 ON communication.notifications (user_id);
CREATE INDEX ix_notifications_created_at ON communication.notifications (created_at);
CREATE INDEX ix_preferences_fk0 ON communication.preferences (user_id);
CREATE INDEX ix_push_tokens_fk0 ON communication.push_tokens (user_id);
CREATE INDEX ix_template_versions_fk0 ON communication.template_versions (template_id);
CREATE INDEX ix_deliveries_fk0 ON communication.deliveries (notification_id);
CREATE INDEX ix_delivery_attempts_fk0 ON communication.delivery_attempts (delivery_id);
CREATE INDEX ix_legal_documents_fk0 ON compliance.legal_documents (file_id);
CREATE INDEX ix_terms_acceptances_fk0 ON compliance.terms_acceptances (user_id);
CREATE INDEX ix_terms_acceptances_fk1 ON compliance.terms_acceptances (document_id);
CREATE INDEX ix_consents_fk0 ON compliance.consents (user_id);
CREATE INDEX ix_privacy_requests_fk0 ON compliance.privacy_requests (user_id);
CREATE INDEX ix_export_requests_fk0 ON compliance.export_requests (request_id);
CREATE INDEX ix_export_requests_fk1 ON compliance.export_requests (file_id);
CREATE INDEX ix_export_requests_expires_at ON compliance.export_requests (expires_at);
CREATE INDEX ix_deletion_requests_fk0 ON compliance.deletion_requests (request_id);
CREATE INDEX ix_deletion_requests_scheduled_at ON compliance.deletion_requests (scheduled_at);
CREATE INDEX ix_content_reports_fk0 ON compliance.content_reports (reporter_id);
CREATE INDEX ix_content_reports_fk1 ON compliance.content_reports (review_org_id,review_id);
CREATE INDEX ix_moderation_cases_fk0 ON compliance.moderation_cases (report_id);
CREATE INDEX ix_moderation_cases_fk1 ON compliance.moderation_cases (assigned_to);
CREATE INDEX ix_grievances_fk0 ON compliance.grievances (user_id);
CREATE INDEX ix_grievances_created_at ON compliance.grievances (created_at);
CREATE INDEX ix_legal_holds_fk0 ON compliance.legal_holds (user_id);
CREATE INDEX ix_guardian_consents_fk0 ON compliance.guardian_consents (player_id);
CREATE INDEX ix_guardian_consents_fk1 ON compliance.guardian_consents (guardian_id);
CREATE INDEX ix_files_fk0 ON operations.files (owner_id);
CREATE INDEX ix_upload_intents_fk0 ON operations.upload_intents (file_id);
CREATE INDEX ix_upload_intents_expires_at ON operations.upload_intents (expires_at);
CREATE INDEX ix_file_scan_events_fk0 ON operations.file_scan_events (file_id);
CREATE INDEX ix_report_jobs_fk0 ON operations.report_jobs (requested_by);
CREATE INDEX ix_report_jobs_fk1 ON operations.report_jobs (file_id);
CREATE INDEX ix_jobs_scheduled_at ON operations.jobs (scheduled_at);
CREATE INDEX ix_job_attempts_fk0 ON operations.job_attempts (job_id);
CREATE INDEX ix_outbox_events_created_at ON operations.outbox_events (created_at);
CREATE INDEX ix_dead_letter_events_fk0 ON operations.dead_letter_events (event_id);
CREATE INDEX ix_idempotency_keys_fk0 ON operations.idempotency_keys (user_id);
CREATE INDEX ix_idempotency_keys_expires_at ON operations.idempotency_keys (expires_at);
CREATE INDEX ix_audit_logs_fk0 ON operations.audit_logs (actor_id);
CREATE INDEX ix_audit_logs_occurred_at ON operations.audit_logs (occurred_at);
CREATE INDEX ix_security_events_fk0 ON operations.security_events (user_id);
CREATE INDEX ix_security_events_occurred_at ON operations.security_events (occurred_at);
CREATE INDEX ix_user_profiles_fk0 ON iam.user_profiles (user_id);
CREATE INDEX ix_user_profiles_fk1 ON iam.user_profiles (avatar_file_id);
CREATE INDEX ix_ground_contacts_fk1 ON venue.ground_contacts (organization_id,ground_id);
CREATE INDEX ix_booking_events_fk1 ON reservation.booking_events (organization_id,booking_id);
CREATE INDEX ix_booking_events_occurred_at ON reservation.booking_events (organization_id,occurred_at);
CREATE INDEX ix_payment_allocations_fk1 ON finance.payment_allocations (organization_id,payment_id);
CREATE INDEX ix_payment_allocations_fk2 ON finance.payment_allocations (organization_id,order_id);
CREATE INDEX ix_match_status_history_fk1 ON cricket.match_status_history (organization_id,match_id);
CREATE INDEX ix_deletion_actions_fk0 ON compliance.deletion_actions (request_id);
CREATE INDEX ix_file_access_events_fk0 ON operations.file_access_events (file_id);
CREATE INDEX ix_file_access_events_fk1 ON operations.file_access_events (user_id);
CREATE INDEX ix_file_access_events_occurred_at ON operations.file_access_events (occurred_at);
ALTER TABLE communication.announcements ENABLE ROW LEVEL SECURITY;
ALTER TABLE communication.announcements FORCE ROW LEVEL SECURITY;
REVOKE ALL ON communication.announcements FROM PUBLIC;
ALTER TABLE communication.deliveries ENABLE ROW LEVEL SECURITY;
ALTER TABLE communication.deliveries FORCE ROW LEVEL SECURITY;
REVOKE ALL ON communication.deliveries FROM PUBLIC;
ALTER TABLE communication.delivery_attempts ENABLE ROW LEVEL SECURITY;
ALTER TABLE communication.delivery_attempts FORCE ROW LEVEL SECURITY;
REVOKE ALL ON communication.delivery_attempts FROM PUBLIC;
ALTER TABLE communication.notifications ENABLE ROW LEVEL SECURITY;
ALTER TABLE communication.notifications FORCE ROW LEVEL SECURITY;
REVOKE ALL ON communication.notifications FROM PUBLIC;
ALTER TABLE communication.preferences ENABLE ROW LEVEL SECURITY;
ALTER TABLE communication.preferences FORCE ROW LEVEL SECURITY;
REVOKE ALL ON communication.preferences FROM PUBLIC;
ALTER TABLE communication.push_tokens ENABLE ROW LEVEL SECURITY;
ALTER TABLE communication.push_tokens FORCE ROW LEVEL SECURITY;
REVOKE ALL ON communication.push_tokens FROM PUBLIC;
ALTER TABLE communication.template_versions ENABLE ROW LEVEL SECURITY;
ALTER TABLE communication.template_versions FORCE ROW LEVEL SECURITY;
REVOKE ALL ON communication.template_versions FROM PUBLIC;
ALTER TABLE communication.templates ENABLE ROW LEVEL SECURITY;
ALTER TABLE communication.templates FORCE ROW LEVEL SECURITY;
REVOKE ALL ON communication.templates FROM PUBLIC;
ALTER TABLE compliance.consents ENABLE ROW LEVEL SECURITY;
ALTER TABLE compliance.consents FORCE ROW LEVEL SECURITY;
REVOKE ALL ON compliance.consents FROM PUBLIC;
ALTER TABLE compliance.content_reports ENABLE ROW LEVEL SECURITY;
ALTER TABLE compliance.content_reports FORCE ROW LEVEL SECURITY;
REVOKE ALL ON compliance.content_reports FROM PUBLIC;
ALTER TABLE compliance.deletion_actions ENABLE ROW LEVEL SECURITY;
ALTER TABLE compliance.deletion_actions FORCE ROW LEVEL SECURITY;
REVOKE ALL ON compliance.deletion_actions FROM PUBLIC;
ALTER TABLE compliance.deletion_requests ENABLE ROW LEVEL SECURITY;
ALTER TABLE compliance.deletion_requests FORCE ROW LEVEL SECURITY;
REVOKE ALL ON compliance.deletion_requests FROM PUBLIC;
ALTER TABLE compliance.export_requests ENABLE ROW LEVEL SECURITY;
ALTER TABLE compliance.export_requests FORCE ROW LEVEL SECURITY;
REVOKE ALL ON compliance.export_requests FROM PUBLIC;
ALTER TABLE compliance.grievances ENABLE ROW LEVEL SECURITY;
ALTER TABLE compliance.grievances FORCE ROW LEVEL SECURITY;
REVOKE ALL ON compliance.grievances FROM PUBLIC;
ALTER TABLE compliance.guardian_consents ENABLE ROW LEVEL SECURITY;
ALTER TABLE compliance.guardian_consents FORCE ROW LEVEL SECURITY;
REVOKE ALL ON compliance.guardian_consents FROM PUBLIC;
ALTER TABLE compliance.legal_documents ENABLE ROW LEVEL SECURITY;
ALTER TABLE compliance.legal_documents FORCE ROW LEVEL SECURITY;
REVOKE ALL ON compliance.legal_documents FROM PUBLIC;
ALTER TABLE compliance.legal_holds ENABLE ROW LEVEL SECURITY;
ALTER TABLE compliance.legal_holds FORCE ROW LEVEL SECURITY;
REVOKE ALL ON compliance.legal_holds FROM PUBLIC;
ALTER TABLE compliance.moderation_cases ENABLE ROW LEVEL SECURITY;
ALTER TABLE compliance.moderation_cases FORCE ROW LEVEL SECURITY;
REVOKE ALL ON compliance.moderation_cases FROM PUBLIC;
ALTER TABLE compliance.privacy_requests ENABLE ROW LEVEL SECURITY;
ALTER TABLE compliance.privacy_requests FORCE ROW LEVEL SECURITY;
REVOKE ALL ON compliance.privacy_requests FROM PUBLIC;
ALTER TABLE compliance.retention_policies ENABLE ROW LEVEL SECURITY;
ALTER TABLE compliance.retention_policies FORCE ROW LEVEL SECURITY;
REVOKE ALL ON compliance.retention_policies FROM PUBLIC;
ALTER TABLE compliance.security_incidents ENABLE ROW LEVEL SECURITY;
ALTER TABLE compliance.security_incidents FORCE ROW LEVEL SECURITY;
REVOKE ALL ON compliance.security_incidents FROM PUBLIC;
ALTER TABLE compliance.terms_acceptances ENABLE ROW LEVEL SECURITY;
ALTER TABLE compliance.terms_acceptances FORCE ROW LEVEL SECURITY;
REVOKE ALL ON compliance.terms_acceptances FROM PUBLIC;
ALTER TABLE cricket.captain_transfers ENABLE ROW LEVEL SECURITY;
ALTER TABLE cricket.captain_transfers FORCE ROW LEVEL SECURITY;
REVOKE ALL ON cricket.captain_transfers FROM PUBLIC;
ALTER TABLE cricket.deliveries ENABLE ROW LEVEL SECURITY;
ALTER TABLE cricket.deliveries FORCE ROW LEVEL SECURITY;
REVOKE ALL ON cricket.deliveries FROM PUBLIC;
ALTER TABLE cricket.innings ENABLE ROW LEVEL SECURITY;
ALTER TABLE cricket.innings FORCE ROW LEVEL SECURITY;
REVOKE ALL ON cricket.innings FROM PUBLIC;
ALTER TABLE cricket.match_officials ENABLE ROW LEVEL SECURITY;
ALTER TABLE cricket.match_officials FORCE ROW LEVEL SECURITY;
REVOKE ALL ON cricket.match_officials FROM PUBLIC;
ALTER TABLE cricket.match_players ENABLE ROW LEVEL SECURITY;
ALTER TABLE cricket.match_players FORCE ROW LEVEL SECURITY;
REVOKE ALL ON cricket.match_players FROM PUBLIC;
ALTER TABLE cricket.match_results ENABLE ROW LEVEL SECURITY;
ALTER TABLE cricket.match_results FORCE ROW LEVEL SECURITY;
REVOKE ALL ON cricket.match_results FROM PUBLIC;
ALTER TABLE cricket.match_status_history ENABLE ROW LEVEL SECURITY;
ALTER TABLE cricket.match_status_history FORCE ROW LEVEL SECURITY;
REVOKE ALL ON cricket.match_status_history FROM PUBLIC;
ALTER TABLE cricket.matches ENABLE ROW LEVEL SECURITY;
ALTER TABLE cricket.matches FORCE ROW LEVEL SECURITY;
REVOKE ALL ON cricket.matches FROM PUBLIC;
ALTER TABLE cricket.opponent_requests ENABLE ROW LEVEL SECURITY;
ALTER TABLE cricket.opponent_requests FORCE ROW LEVEL SECURITY;
REVOKE ALL ON cricket.opponent_requests FROM PUBLIC;
ALTER TABLE cricket.opponent_responses ENABLE ROW LEVEL SECURITY;
ALTER TABLE cricket.opponent_responses FORCE ROW LEVEL SECURITY;
REVOKE ALL ON cricket.opponent_responses FROM PUBLIC;
ALTER TABLE cricket.player_statistics ENABLE ROW LEVEL SECURITY;
ALTER TABLE cricket.player_statistics FORCE ROW LEVEL SECURITY;
REVOKE ALL ON cricket.player_statistics FROM PUBLIC;
ALTER TABLE cricket.players ENABLE ROW LEVEL SECURITY;
ALTER TABLE cricket.players FORCE ROW LEVEL SECURITY;
REVOKE ALL ON cricket.players FROM PUBLIC;
ALTER TABLE cricket.score_events ENABLE ROW LEVEL SECURITY;
ALTER TABLE cricket.score_events FORCE ROW LEVEL SECURITY;
REVOKE ALL ON cricket.score_events FROM PUBLIC;
ALTER TABLE cricket.scoring_corrections ENABLE ROW LEVEL SECURITY;
ALTER TABLE cricket.scoring_corrections FORCE ROW LEVEL SECURITY;
REVOKE ALL ON cricket.scoring_corrections FROM PUBLIC;
ALTER TABLE cricket.team_invitations ENABLE ROW LEVEL SECURITY;
ALTER TABLE cricket.team_invitations FORCE ROW LEVEL SECURITY;
REVOKE ALL ON cricket.team_invitations FROM PUBLIC;
ALTER TABLE cricket.team_join_requests ENABLE ROW LEVEL SECURITY;
ALTER TABLE cricket.team_join_requests FORCE ROW LEVEL SECURITY;
REVOKE ALL ON cricket.team_join_requests FROM PUBLIC;
ALTER TABLE cricket.team_members ENABLE ROW LEVEL SECURITY;
ALTER TABLE cricket.team_members FORCE ROW LEVEL SECURITY;
REVOKE ALL ON cricket.team_members FROM PUBLIC;
ALTER TABLE cricket.team_statistics ENABLE ROW LEVEL SECURITY;
ALTER TABLE cricket.team_statistics FORCE ROW LEVEL SECURITY;
REVOKE ALL ON cricket.team_statistics FROM PUBLIC;
ALTER TABLE cricket.teams ENABLE ROW LEVEL SECURITY;
ALTER TABLE cricket.teams FORCE ROW LEVEL SECURITY;
REVOKE ALL ON cricket.teams FROM PUBLIC;
ALTER TABLE cricket.tosses ENABLE ROW LEVEL SECURITY;
ALTER TABLE cricket.tosses FORCE ROW LEVEL SECURITY;
REVOKE ALL ON cricket.tosses FROM PUBLIC;
ALTER TABLE cricket.wickets ENABLE ROW LEVEL SECURITY;
ALTER TABLE cricket.wickets FORCE ROW LEVEL SECURITY;
REVOKE ALL ON cricket.wickets FROM PUBLIC;
ALTER TABLE engagement.blocked_users ENABLE ROW LEVEL SECURITY;
ALTER TABLE engagement.blocked_users FORCE ROW LEVEL SECURITY;
REVOKE ALL ON engagement.blocked_users FROM PUBLIC;
ALTER TABLE engagement.coupon_redemptions ENABLE ROW LEVEL SECURITY;
ALTER TABLE engagement.coupon_redemptions FORCE ROW LEVEL SECURITY;
REVOKE ALL ON engagement.coupon_redemptions FROM PUBLIC;
ALTER TABLE engagement.coupons ENABLE ROW LEVEL SECURITY;
ALTER TABLE engagement.coupons FORCE ROW LEVEL SECURITY;
REVOKE ALL ON engagement.coupons FROM PUBLIC;
ALTER TABLE engagement.favourites ENABLE ROW LEVEL SECURITY;
ALTER TABLE engagement.favourites FORCE ROW LEVEL SECURITY;
REVOKE ALL ON engagement.favourites FROM PUBLIC;
ALTER TABLE engagement.promotions ENABLE ROW LEVEL SECURITY;
ALTER TABLE engagement.promotions FORCE ROW LEVEL SECURITY;
REVOKE ALL ON engagement.promotions FROM PUBLIC;
ALTER TABLE engagement.referral_codes ENABLE ROW LEVEL SECURITY;
ALTER TABLE engagement.referral_codes FORCE ROW LEVEL SECURITY;
REVOKE ALL ON engagement.referral_codes FROM PUBLIC;
ALTER TABLE engagement.referral_rewards ENABLE ROW LEVEL SECURITY;
ALTER TABLE engagement.referral_rewards FORCE ROW LEVEL SECURITY;
REVOKE ALL ON engagement.referral_rewards FROM PUBLIC;
ALTER TABLE engagement.referrals ENABLE ROW LEVEL SECURITY;
ALTER TABLE engagement.referrals FORCE ROW LEVEL SECURITY;
REVOKE ALL ON engagement.referrals FROM PUBLIC;
ALTER TABLE engagement.review_history ENABLE ROW LEVEL SECURITY;
ALTER TABLE engagement.review_history FORCE ROW LEVEL SECURITY;
REVOKE ALL ON engagement.review_history FROM PUBLIC;
ALTER TABLE engagement.review_media ENABLE ROW LEVEL SECURITY;
ALTER TABLE engagement.review_media FORCE ROW LEVEL SECURITY;
REVOKE ALL ON engagement.review_media FROM PUBLIC;
ALTER TABLE engagement.review_responses ENABLE ROW LEVEL SECURITY;
ALTER TABLE engagement.review_responses FORCE ROW LEVEL SECURITY;
REVOKE ALL ON engagement.review_responses FROM PUBLIC;
ALTER TABLE engagement.reviews ENABLE ROW LEVEL SECURITY;
ALTER TABLE engagement.reviews FORCE ROW LEVEL SECURITY;
REVOKE ALL ON engagement.reviews FROM PUBLIC;
ALTER TABLE finance.accounts ENABLE ROW LEVEL SECURITY;
ALTER TABLE finance.accounts FORCE ROW LEVEL SECURITY;
REVOKE ALL ON finance.accounts FROM PUBLIC;
ALTER TABLE finance.approvals ENABLE ROW LEVEL SECURITY;
ALTER TABLE finance.approvals FORCE ROW LEVEL SECURITY;
REVOKE ALL ON finance.approvals FROM PUBLIC;
ALTER TABLE finance.commission_rules ENABLE ROW LEVEL SECURITY;
ALTER TABLE finance.commission_rules FORCE ROW LEVEL SECURITY;
REVOKE ALL ON finance.commission_rules FROM PUBLIC;
ALTER TABLE finance.commissions ENABLE ROW LEVEL SECURITY;
ALTER TABLE finance.commissions FORCE ROW LEVEL SECURITY;
REVOKE ALL ON finance.commissions FROM PUBLIC;
ALTER TABLE finance.credit_notes ENABLE ROW LEVEL SECURITY;
ALTER TABLE finance.credit_notes FORCE ROW LEVEL SECURITY;
REVOKE ALL ON finance.credit_notes FROM PUBLIC;
ALTER TABLE finance.invoice_lines ENABLE ROW LEVEL SECURITY;
ALTER TABLE finance.invoice_lines FORCE ROW LEVEL SECURITY;
REVOKE ALL ON finance.invoice_lines FROM PUBLIC;
ALTER TABLE finance.invoices ENABLE ROW LEVEL SECURITY;
ALTER TABLE finance.invoices FORCE ROW LEVEL SECURITY;
REVOKE ALL ON finance.invoices FROM PUBLIC;
ALTER TABLE finance.payment_allocations ENABLE ROW LEVEL SECURITY;
ALTER TABLE finance.payment_allocations FORCE ROW LEVEL SECURITY;
REVOKE ALL ON finance.payment_allocations FROM PUBLIC;
ALTER TABLE finance.payment_attempts ENABLE ROW LEVEL SECURITY;
ALTER TABLE finance.payment_attempts FORCE ROW LEVEL SECURITY;
REVOKE ALL ON finance.payment_attempts FROM PUBLIC;
ALTER TABLE finance.payment_events ENABLE ROW LEVEL SECURITY;
ALTER TABLE finance.payment_events FORCE ROW LEVEL SECURITY;
REVOKE ALL ON finance.payment_events FROM PUBLIC;
ALTER TABLE finance.payment_orders ENABLE ROW LEVEL SECURITY;
ALTER TABLE finance.payment_orders FORCE ROW LEVEL SECURITY;
REVOKE ALL ON finance.payment_orders FROM PUBLIC;
ALTER TABLE finance.payout_account_changes ENABLE ROW LEVEL SECURITY;
ALTER TABLE finance.payout_account_changes FORCE ROW LEVEL SECURITY;
REVOKE ALL ON finance.payout_account_changes FROM PUBLIC;
ALTER TABLE finance.payout_accounts ENABLE ROW LEVEL SECURITY;
ALTER TABLE finance.payout_accounts FORCE ROW LEVEL SECURITY;
REVOKE ALL ON finance.payout_accounts FROM PUBLIC;
ALTER TABLE finance.payouts ENABLE ROW LEVEL SECURITY;
ALTER TABLE finance.payouts FORCE ROW LEVEL SECURITY;
REVOKE ALL ON finance.payouts FROM PUBLIC;
ALTER TABLE finance.reconciliation_items ENABLE ROW LEVEL SECURITY;
ALTER TABLE finance.reconciliation_items FORCE ROW LEVEL SECURITY;
REVOKE ALL ON finance.reconciliation_items FROM PUBLIC;
ALTER TABLE finance.reconciliation_runs ENABLE ROW LEVEL SECURITY;
ALTER TABLE finance.reconciliation_runs FORCE ROW LEVEL SECURITY;
REVOKE ALL ON finance.reconciliation_runs FROM PUBLIC;
ALTER TABLE finance.refund_events ENABLE ROW LEVEL SECURITY;
ALTER TABLE finance.refund_events FORCE ROW LEVEL SECURITY;
REVOKE ALL ON finance.refund_events FROM PUBLIC;
ALTER TABLE finance.refund_requests ENABLE ROW LEVEL SECURITY;
ALTER TABLE finance.refund_requests FORCE ROW LEVEL SECURITY;
REVOKE ALL ON finance.refund_requests FROM PUBLIC;
ALTER TABLE finance.settlement_lines ENABLE ROW LEVEL SECURITY;
ALTER TABLE finance.settlement_lines FORCE ROW LEVEL SECURITY;
REVOKE ALL ON finance.settlement_lines FROM PUBLIC;
ALTER TABLE finance.settlements ENABLE ROW LEVEL SECURITY;
ALTER TABLE finance.settlements FORCE ROW LEVEL SECURITY;
REVOKE ALL ON finance.settlements FROM PUBLIC;
ALTER TABLE finance.tax_lines ENABLE ROW LEVEL SECURITY;
ALTER TABLE finance.tax_lines FORCE ROW LEVEL SECURITY;
REVOKE ALL ON finance.tax_lines FROM PUBLIC;
ALTER TABLE iam.account_status_history ENABLE ROW LEVEL SECURITY;
ALTER TABLE iam.account_status_history FORCE ROW LEVEL SECURITY;
REVOKE ALL ON iam.account_status_history FROM PUBLIC;
ALTER TABLE iam.devices ENABLE ROW LEVEL SECURITY;
ALTER TABLE iam.devices FORCE ROW LEVEL SECURITY;
REVOKE ALL ON iam.devices FROM PUBLIC;
ALTER TABLE iam.login_events ENABLE ROW LEVEL SECURITY;
ALTER TABLE iam.login_events FORCE ROW LEVEL SECURITY;
REVOKE ALL ON iam.login_events FROM PUBLIC;
ALTER TABLE iam.mfa_challenges ENABLE ROW LEVEL SECURITY;
ALTER TABLE iam.mfa_challenges FORCE ROW LEVEL SECURITY;
REVOKE ALL ON iam.mfa_challenges FROM PUBLIC;
ALTER TABLE iam.permissions ENABLE ROW LEVEL SECURITY;
ALTER TABLE iam.permissions FORCE ROW LEVEL SECURITY;
REVOKE ALL ON iam.permissions FROM PUBLIC;
ALTER TABLE iam.refresh_tokens ENABLE ROW LEVEL SECURITY;
ALTER TABLE iam.refresh_tokens FORCE ROW LEVEL SECURITY;
REVOKE ALL ON iam.refresh_tokens FROM PUBLIC;
ALTER TABLE iam.role_permissions ENABLE ROW LEVEL SECURITY;
ALTER TABLE iam.role_permissions FORCE ROW LEVEL SECURITY;
REVOKE ALL ON iam.role_permissions FROM PUBLIC;
ALTER TABLE iam.roles ENABLE ROW LEVEL SECURITY;
ALTER TABLE iam.roles FORCE ROW LEVEL SECURITY;
REVOKE ALL ON iam.roles FROM PUBLIC;
ALTER TABLE iam.sessions ENABLE ROW LEVEL SECURITY;
ALTER TABLE iam.sessions FORCE ROW LEVEL SECURITY;
REVOKE ALL ON iam.sessions FROM PUBLIC;
ALTER TABLE iam.user_preferences ENABLE ROW LEVEL SECURITY;
ALTER TABLE iam.user_preferences FORCE ROW LEVEL SECURITY;
REVOKE ALL ON iam.user_preferences FROM PUBLIC;
ALTER TABLE iam.user_profiles ENABLE ROW LEVEL SECURITY;
ALTER TABLE iam.user_profiles FORCE ROW LEVEL SECURITY;
REVOKE ALL ON iam.user_profiles FROM PUBLIC;
ALTER TABLE iam.user_roles ENABLE ROW LEVEL SECURITY;
ALTER TABLE iam.user_roles FORCE ROW LEVEL SECURITY;
REVOKE ALL ON iam.user_roles FROM PUBLIC;
ALTER TABLE iam.users ENABLE ROW LEVEL SECURITY;
ALTER TABLE iam.users FORCE ROW LEVEL SECURITY;
REVOKE ALL ON iam.users FROM PUBLIC;
ALTER TABLE master.ball_types ENABLE ROW LEVEL SECURITY;
ALTER TABLE master.ball_types FORCE ROW LEVEL SECURITY;
REVOKE ALL ON master.ball_types FROM PUBLIC;
ALTER TABLE master.cancellation_reasons ENABLE ROW LEVEL SECURITY;
ALTER TABLE master.cancellation_reasons FORCE ROW LEVEL SECURITY;
REVOKE ALL ON master.cancellation_reasons FROM PUBLIC;
ALTER TABLE master.cities ENABLE ROW LEVEL SECURITY;
ALTER TABLE master.cities FORCE ROW LEVEL SECURITY;
REVOKE ALL ON master.cities FROM PUBLIC;
ALTER TABLE master.countries ENABLE ROW LEVEL SECURITY;
ALTER TABLE master.countries FORCE ROW LEVEL SECURITY;
REVOKE ALL ON master.countries FROM PUBLIC;
ALTER TABLE master.currencies ENABLE ROW LEVEL SECURITY;
ALTER TABLE master.currencies FORCE ROW LEVEL SECURITY;
REVOKE ALL ON master.currencies FROM PUBLIC;
ALTER TABLE master.document_types ENABLE ROW LEVEL SECURITY;
ALTER TABLE master.document_types FORCE ROW LEVEL SECURITY;
REVOKE ALL ON master.document_types FROM PUBLIC;
ALTER TABLE master.facility_types ENABLE ROW LEVEL SECURITY;
ALTER TABLE master.facility_types FORCE ROW LEVEL SECURITY;
REVOKE ALL ON master.facility_types FROM PUBLIC;
ALTER TABLE master.languages ENABLE ROW LEVEL SECURITY;
ALTER TABLE master.languages FORCE ROW LEVEL SECURITY;
REVOKE ALL ON master.languages FROM PUBLIC;
ALTER TABLE master.match_formats ENABLE ROW LEVEL SECURITY;
ALTER TABLE master.match_formats FORCE ROW LEVEL SECURITY;
REVOKE ALL ON master.match_formats FROM PUBLIC;
ALTER TABLE master.states ENABLE ROW LEVEL SECURITY;
ALTER TABLE master.states FORCE ROW LEVEL SECURITY;
REVOKE ALL ON master.states FROM PUBLIC;
ALTER TABLE master.surface_types ENABLE ROW LEVEL SECURITY;
ALTER TABLE master.surface_types FORCE ROW LEVEL SECURITY;
REVOKE ALL ON master.surface_types FROM PUBLIC;
ALTER TABLE master.tax_categories ENABLE ROW LEVEL SECURITY;
ALTER TABLE master.tax_categories FORCE ROW LEVEL SECURITY;
REVOKE ALL ON master.tax_categories FROM PUBLIC;
ALTER TABLE operations.audit_logs ENABLE ROW LEVEL SECURITY;
ALTER TABLE operations.audit_logs FORCE ROW LEVEL SECURITY;
REVOKE ALL ON operations.audit_logs FROM PUBLIC;
ALTER TABLE operations.dead_letter_events ENABLE ROW LEVEL SECURITY;
ALTER TABLE operations.dead_letter_events FORCE ROW LEVEL SECURITY;
REVOKE ALL ON operations.dead_letter_events FROM PUBLIC;
ALTER TABLE operations.feature_flags ENABLE ROW LEVEL SECURITY;
ALTER TABLE operations.feature_flags FORCE ROW LEVEL SECURITY;
REVOKE ALL ON operations.feature_flags FROM PUBLIC;
ALTER TABLE operations.file_access_events ENABLE ROW LEVEL SECURITY;
ALTER TABLE operations.file_access_events FORCE ROW LEVEL SECURITY;
REVOKE ALL ON operations.file_access_events FROM PUBLIC;
ALTER TABLE operations.file_scan_events ENABLE ROW LEVEL SECURITY;
ALTER TABLE operations.file_scan_events FORCE ROW LEVEL SECURITY;
REVOKE ALL ON operations.file_scan_events FROM PUBLIC;
ALTER TABLE operations.files ENABLE ROW LEVEL SECURITY;
ALTER TABLE operations.files FORCE ROW LEVEL SECURITY;
REVOKE ALL ON operations.files FROM PUBLIC;
ALTER TABLE operations.idempotency_keys ENABLE ROW LEVEL SECURITY;
ALTER TABLE operations.idempotency_keys FORCE ROW LEVEL SECURITY;
REVOKE ALL ON operations.idempotency_keys FROM PUBLIC;
ALTER TABLE operations.job_attempts ENABLE ROW LEVEL SECURITY;
ALTER TABLE operations.job_attempts FORCE ROW LEVEL SECURITY;
REVOKE ALL ON operations.job_attempts FROM PUBLIC;
ALTER TABLE operations.jobs ENABLE ROW LEVEL SECURITY;
ALTER TABLE operations.jobs FORCE ROW LEVEL SECURITY;
REVOKE ALL ON operations.jobs FROM PUBLIC;
ALTER TABLE operations.outbox_events ENABLE ROW LEVEL SECURITY;
ALTER TABLE operations.outbox_events FORCE ROW LEVEL SECURITY;
REVOKE ALL ON operations.outbox_events FROM PUBLIC;
ALTER TABLE operations.report_jobs ENABLE ROW LEVEL SECURITY;
ALTER TABLE operations.report_jobs FORCE ROW LEVEL SECURITY;
REVOKE ALL ON operations.report_jobs FROM PUBLIC;
ALTER TABLE operations.security_events ENABLE ROW LEVEL SECURITY;
ALTER TABLE operations.security_events FORCE ROW LEVEL SECURITY;
REVOKE ALL ON operations.security_events FROM PUBLIC;
ALTER TABLE operations.system_settings ENABLE ROW LEVEL SECURITY;
ALTER TABLE operations.system_settings FORCE ROW LEVEL SECURITY;
REVOKE ALL ON operations.system_settings FROM PUBLIC;
ALTER TABLE operations.upload_intents ENABLE ROW LEVEL SECURITY;
ALTER TABLE operations.upload_intents FORCE ROW LEVEL SECURITY;
REVOKE ALL ON operations.upload_intents FROM PUBLIC;
ALTER TABLE operations.webhook_events ENABLE ROW LEVEL SECURITY;
ALTER TABLE operations.webhook_events FORCE ROW LEVEL SECURITY;
REVOKE ALL ON operations.webhook_events FROM PUBLIC;
ALTER TABLE organization.addresses ENABLE ROW LEVEL SECURITY;
ALTER TABLE organization.addresses FORCE ROW LEVEL SECURITY;
REVOKE ALL ON organization.addresses FROM PUBLIC;
ALTER TABLE organization.contacts ENABLE ROW LEVEL SECURITY;
ALTER TABLE organization.contacts FORCE ROW LEVEL SECURITY;
REVOKE ALL ON organization.contacts FROM PUBLIC;
ALTER TABLE organization.ground_assignments ENABLE ROW LEVEL SECURITY;
ALTER TABLE organization.ground_assignments FORCE ROW LEVEL SECURITY;
REVOKE ALL ON organization.ground_assignments FROM PUBLIC;
ALTER TABLE organization.invitations ENABLE ROW LEVEL SECURITY;
ALTER TABLE organization.invitations FORCE ROW LEVEL SECURITY;
REVOKE ALL ON organization.invitations FROM PUBLIC;
ALTER TABLE organization.member_roles ENABLE ROW LEVEL SECURITY;
ALTER TABLE organization.member_roles FORCE ROW LEVEL SECURITY;
REVOKE ALL ON organization.member_roles FROM PUBLIC;
ALTER TABLE organization.members ENABLE ROW LEVEL SECURITY;
ALTER TABLE organization.members FORCE ROW LEVEL SECURITY;
REVOKE ALL ON organization.members FROM PUBLIC;
ALTER TABLE organization.ownership_transfers ENABLE ROW LEVEL SECURITY;
ALTER TABLE organization.ownership_transfers FORCE ROW LEVEL SECURITY;
REVOKE ALL ON organization.ownership_transfers FROM PUBLIC;
ALTER TABLE organization.settings ENABLE ROW LEVEL SECURITY;
ALTER TABLE organization.settings FORCE ROW LEVEL SECURITY;
REVOKE ALL ON organization.settings FROM PUBLIC;
ALTER TABLE organization.status_history ENABLE ROW LEVEL SECURITY;
ALTER TABLE organization.status_history FORCE ROW LEVEL SECURITY;
REVOKE ALL ON organization.status_history FROM PUBLIC;
ALTER TABLE organization.verification_documents ENABLE ROW LEVEL SECURITY;
ALTER TABLE organization.verification_documents FORCE ROW LEVEL SECURITY;
REVOKE ALL ON organization.verification_documents FROM PUBLIC;
ALTER TABLE organization.verification_requests ENABLE ROW LEVEL SECURITY;
ALTER TABLE organization.verification_requests FORCE ROW LEVEL SECURITY;
REVOKE ALL ON organization.verification_requests FROM PUBLIC;
ALTER TABLE reservation.booking_events ENABLE ROW LEVEL SECURITY;
ALTER TABLE reservation.booking_events FORCE ROW LEVEL SECURITY;
REVOKE ALL ON reservation.booking_events FROM PUBLIC;
ALTER TABLE reservation.booking_notes ENABLE ROW LEVEL SECURITY;
ALTER TABLE reservation.booking_notes FORCE ROW LEVEL SECURITY;
REVOKE ALL ON reservation.booking_notes FROM PUBLIC;
ALTER TABLE reservation.booking_participants ENABLE ROW LEVEL SECURITY;
ALTER TABLE reservation.booking_participants FORCE ROW LEVEL SECURITY;
REVOKE ALL ON reservation.booking_participants FROM PUBLIC;
ALTER TABLE reservation.booking_price_snapshots ENABLE ROW LEVEL SECURITY;
ALTER TABLE reservation.booking_price_snapshots FORCE ROW LEVEL SECURITY;
REVOKE ALL ON reservation.booking_price_snapshots FROM PUBLIC;
ALTER TABLE reservation.booking_status_history ENABLE ROW LEVEL SECURITY;
ALTER TABLE reservation.booking_status_history FORCE ROW LEVEL SECURITY;
REVOKE ALL ON reservation.booking_status_history FROM PUBLIC;
ALTER TABLE reservation.bookings ENABLE ROW LEVEL SECURITY;
ALTER TABLE reservation.bookings FORCE ROW LEVEL SECURITY;
REVOKE ALL ON reservation.bookings FROM PUBLIC;
ALTER TABLE reservation.cancellation_quotes ENABLE ROW LEVEL SECURITY;
ALTER TABLE reservation.cancellation_quotes FORCE ROW LEVEL SECURITY;
REVOKE ALL ON reservation.cancellation_quotes FROM PUBLIC;
ALTER TABLE reservation.cancellations ENABLE ROW LEVEL SECURITY;
ALTER TABLE reservation.cancellations FORCE ROW LEVEL SECURITY;
REVOKE ALL ON reservation.cancellations FROM PUBLIC;
ALTER TABLE reservation.checkin_tokens ENABLE ROW LEVEL SECURITY;
ALTER TABLE reservation.checkin_tokens FORCE ROW LEVEL SECURITY;
REVOKE ALL ON reservation.checkin_tokens FROM PUBLIC;
ALTER TABLE reservation.checkins ENABLE ROW LEVEL SECURITY;
ALTER TABLE reservation.checkins FORCE ROW LEVEL SECURITY;
REVOKE ALL ON reservation.checkins FROM PUBLIC;
ALTER TABLE reservation.hold_events ENABLE ROW LEVEL SECURITY;
ALTER TABLE reservation.hold_events FORCE ROW LEVEL SECURITY;
REVOKE ALL ON reservation.hold_events FROM PUBLIC;
ALTER TABLE reservation.holds ENABLE ROW LEVEL SECURITY;
ALTER TABLE reservation.holds FORCE ROW LEVEL SECURITY;
REVOKE ALL ON reservation.holds FROM PUBLIC;
ALTER TABLE reservation.maintenance_blocks ENABLE ROW LEVEL SECURITY;
ALTER TABLE reservation.maintenance_blocks FORCE ROW LEVEL SECURITY;
REVOKE ALL ON reservation.maintenance_blocks FROM PUBLIC;
ALTER TABLE reservation.manual_booking_details ENABLE ROW LEVEL SECURITY;
ALTER TABLE reservation.manual_booking_details FORCE ROW LEVEL SECURITY;
REVOKE ALL ON reservation.manual_booking_details FROM PUBLIC;
ALTER TABLE reservation.quote_lines ENABLE ROW LEVEL SECURITY;
ALTER TABLE reservation.quote_lines FORCE ROW LEVEL SECURITY;
REVOKE ALL ON reservation.quote_lines FROM PUBLIC;
ALTER TABLE reservation.quotes ENABLE ROW LEVEL SECURITY;
ALTER TABLE reservation.quotes FORCE ROW LEVEL SECURITY;
REVOKE ALL ON reservation.quotes FROM PUBLIC;
ALTER TABLE reservation.reschedule_quotes ENABLE ROW LEVEL SECURITY;
ALTER TABLE reservation.reschedule_quotes FORCE ROW LEVEL SECURITY;
REVOKE ALL ON reservation.reschedule_quotes FROM PUBLIC;
ALTER TABLE reservation.reschedules ENABLE ROW LEVEL SECURITY;
ALTER TABLE reservation.reschedules FORCE ROW LEVEL SECURITY;
REVOKE ALL ON reservation.reschedules FROM PUBLIC;
ALTER TABLE tournament.bracket_edges ENABLE ROW LEVEL SECURITY;
ALTER TABLE tournament.bracket_edges FORCE ROW LEVEL SECURITY;
REVOKE ALL ON tournament.bracket_edges FROM PUBLIC;
ALTER TABLE tournament.fixture_reservations ENABLE ROW LEVEL SECURITY;
ALTER TABLE tournament.fixture_reservations FORCE ROW LEVEL SECURITY;
REVOKE ALL ON tournament.fixture_reservations FROM PUBLIC;
ALTER TABLE tournament.fixtures ENABLE ROW LEVEL SECURITY;
ALTER TABLE tournament.fixtures FORCE ROW LEVEL SECURITY;
REVOKE ALL ON tournament.fixtures FROM PUBLIC;
ALTER TABLE tournament.group_teams ENABLE ROW LEVEL SECURITY;
ALTER TABLE tournament.group_teams FORCE ROW LEVEL SECURITY;
REVOKE ALL ON tournament.group_teams FROM PUBLIC;
ALTER TABLE tournament.groups ENABLE ROW LEVEL SECURITY;
ALTER TABLE tournament.groups FORCE ROW LEVEL SECURITY;
REVOKE ALL ON tournament.groups FROM PUBLIC;
ALTER TABLE tournament.officials ENABLE ROW LEVEL SECURITY;
ALTER TABLE tournament.officials FORCE ROW LEVEL SECURITY;
REVOKE ALL ON tournament.officials FROM PUBLIC;
ALTER TABLE tournament.registration_players ENABLE ROW LEVEL SECURITY;
ALTER TABLE tournament.registration_players FORCE ROW LEVEL SECURITY;
REVOKE ALL ON tournament.registration_players FROM PUBLIC;
ALTER TABLE tournament.registrations ENABLE ROW LEVEL SECURITY;
ALTER TABLE tournament.registrations FORCE ROW LEVEL SECURITY;
REVOKE ALL ON tournament.registrations FROM PUBLIC;
ALTER TABLE tournament.rules ENABLE ROW LEVEL SECURITY;
ALTER TABLE tournament.rules FORCE ROW LEVEL SECURITY;
REVOKE ALL ON tournament.rules FROM PUBLIC;
ALTER TABLE tournament.stages ENABLE ROW LEVEL SECURITY;
ALTER TABLE tournament.stages FORCE ROW LEVEL SECURITY;
REVOKE ALL ON tournament.stages FROM PUBLIC;
ALTER TABLE tournament.standings ENABLE ROW LEVEL SECURITY;
ALTER TABLE tournament.standings FORCE ROW LEVEL SECURITY;
REVOKE ALL ON tournament.standings FROM PUBLIC;
ALTER TABLE tournament.status_history ENABLE ROW LEVEL SECURITY;
ALTER TABLE tournament.status_history FORCE ROW LEVEL SECURITY;
REVOKE ALL ON tournament.status_history FROM PUBLIC;
ALTER TABLE tournament.tournaments ENABLE ROW LEVEL SECURITY;
ALTER TABLE tournament.tournaments FORCE ROW LEVEL SECURITY;
REVOKE ALL ON tournament.tournaments FROM PUBLIC;
ALTER TABLE tournament.venues ENABLE ROW LEVEL SECURITY;
ALTER TABLE tournament.venues FORCE ROW LEVEL SECURITY;
REVOKE ALL ON tournament.venues FROM PUBLIC;
ALTER TABLE venue.area_ball_types ENABLE ROW LEVEL SECURITY;
ALTER TABLE venue.area_ball_types FORCE ROW LEVEL SECURITY;
REVOKE ALL ON venue.area_ball_types FROM PUBLIC;
ALTER TABLE venue.area_match_formats ENABLE ROW LEVEL SECURITY;
ALTER TABLE venue.area_match_formats FORCE ROW LEVEL SECURITY;
REVOKE ALL ON venue.area_match_formats FROM PUBLIC;
ALTER TABLE venue.area_surfaces ENABLE ROW LEVEL SECURITY;
ALTER TABLE venue.area_surfaces FORCE ROW LEVEL SECURITY;
REVOKE ALL ON venue.area_surfaces FROM PUBLIC;
ALTER TABLE venue.booking_policies ENABLE ROW LEVEL SECURITY;
ALTER TABLE venue.booking_policies FORCE ROW LEVEL SECURITY;
REVOKE ALL ON venue.booking_policies FROM PUBLIC;
ALTER TABLE venue.cancellation_rules ENABLE ROW LEVEL SECURITY;
ALTER TABLE venue.cancellation_rules FORCE ROW LEVEL SECURITY;
REVOKE ALL ON venue.cancellation_rules FROM PUBLIC;
ALTER TABLE venue.ground_addresses ENABLE ROW LEVEL SECURITY;
ALTER TABLE venue.ground_addresses FORCE ROW LEVEL SECURITY;
REVOKE ALL ON venue.ground_addresses FROM PUBLIC;
ALTER TABLE venue.ground_contacts ENABLE ROW LEVEL SECURITY;
ALTER TABLE venue.ground_contacts FORCE ROW LEVEL SECURITY;
REVOKE ALL ON venue.ground_contacts FROM PUBLIC;
ALTER TABLE venue.ground_facilities ENABLE ROW LEVEL SECURITY;
ALTER TABLE venue.ground_facilities FORCE ROW LEVEL SECURITY;
REVOKE ALL ON venue.ground_facilities FROM PUBLIC;
ALTER TABLE venue.ground_media ENABLE ROW LEVEL SECURITY;
ALTER TABLE venue.ground_media FORCE ROW LEVEL SECURITY;
REVOKE ALL ON venue.ground_media FROM PUBLIC;
ALTER TABLE venue.ground_status_history ENABLE ROW LEVEL SECURITY;
ALTER TABLE venue.ground_status_history FORCE ROW LEVEL SECURITY;
REVOKE ALL ON venue.ground_status_history FROM PUBLIC;
ALTER TABLE venue.ground_verifications ENABLE ROW LEVEL SECURITY;
ALTER TABLE venue.ground_verifications FORCE ROW LEVEL SECURITY;
REVOKE ALL ON venue.ground_verifications FROM PUBLIC;
ALTER TABLE venue.operating_hours ENABLE ROW LEVEL SECURITY;
ALTER TABLE venue.operating_hours FORCE ROW LEVEL SECURITY;
REVOKE ALL ON venue.operating_hours FROM PUBLIC;
ALTER TABLE venue.price_rules ENABLE ROW LEVEL SECURITY;
ALTER TABLE venue.price_rules FORCE ROW LEVEL SECURITY;
REVOKE ALL ON venue.price_rules FROM PUBLIC;
ALTER TABLE venue.resource_mapping_history ENABLE ROW LEVEL SECURITY;
ALTER TABLE venue.resource_mapping_history FORCE ROW LEVEL SECURITY;
REVOKE ALL ON venue.resource_mapping_history FROM PUBLIC;
ALTER TABLE venue.special_hours ENABLE ROW LEVEL SECURITY;
ALTER TABLE venue.special_hours FORCE ROW LEVEL SECURITY;
REVOKE ALL ON venue.special_hours FROM PUBLIC;
