-- Property insurance sample, Adobe AIR local SQLite schema (synthetic, non-production).
-- Status: written by hand, NOT executed against any SQLite engine. Statements end with ";" at line end.
-- tools/gen_schema_as.js turns this file into src/pi/db/SchemaSql.as (do not hand-edit that file).
-- Money is stored as integer minor units (cents). Dates are ISO text: yyyy-MM-dd, timestamps yyyy-MM-dd HH:mm:ss (UTC).

CREATE TABLE app_config (
  key TEXT PRIMARY KEY,
  value TEXT NOT NULL,
  updated_at TEXT
);

CREATE TABLE counter (
  name TEXT PRIMARY KEY,
  value INTEGER NOT NULL DEFAULT 0
);

CREATE TABLE app_user (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  username TEXT NOT NULL UNIQUE,
  display_name TEXT NOT NULL,
  role TEXT NOT NULL CHECK (role IN ('Admin','Underwriter','Adjuster','Billing','CSR','Manager','ReadOnly')),
  salt TEXT NOT NULL,
  pw_hash TEXT NOT NULL,
  iterations INTEGER NOT NULL CHECK (iterations >= 1),
  active INTEGER NOT NULL DEFAULT 1 CHECK (active IN (0,1)),
  failed_count INTEGER NOT NULL DEFAULT 0,
  locked_until TEXT,
  must_change INTEGER NOT NULL DEFAULT 0 CHECK (must_change IN (0,1)),
  created_at TEXT NOT NULL,
  last_login TEXT
);

CREATE TABLE audit_log (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  ts TEXT NOT NULL,
  user_id INTEGER,
  username TEXT,
  entity TEXT NOT NULL,
  entity_id TEXT,
  action TEXT NOT NULL,
  outcome TEXT NOT NULL,
  detail TEXT
);
CREATE INDEX ix_audit_ts ON audit_log(ts);
CREATE INDEX ix_audit_entity ON audit_log(entity, entity_id);

CREATE TABLE error_log (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  ts TEXT NOT NULL,
  level TEXT NOT NULL,
  source TEXT NOT NULL,
  message TEXT NOT NULL
);

CREATE TABLE customer (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  ref TEXT NOT NULL UNIQUE,
  cust_type TEXT NOT NULL CHECK (cust_type IN ('Individual','Business')),
  first_name TEXT,
  last_name TEXT,
  org_name TEXT,
  email TEXT,
  phone TEXT,
  dob TEXT,
  address1 TEXT NOT NULL,
  city TEXT NOT NULL,
  state TEXT NOT NULL,
  zip TEXT NOT NULL,
  status TEXT NOT NULL DEFAULT 'Active' CHECK (status IN ('Active','Inactive')),
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL,
  created_by TEXT
);
CREATE INDEX ix_customer_name ON customer(last_name, first_name);
CREATE INDEX ix_customer_org ON customer(org_name);
CREATE INDEX ix_customer_email ON customer(email);

CREATE TABLE property (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  customer_id INTEGER NOT NULL REFERENCES customer(id),
  address1 TEXT NOT NULL,
  city TEXT NOT NULL,
  state TEXT NOT NULL,
  zip TEXT NOT NULL,
  construction TEXT NOT NULL CHECK (construction IN ('Frame','Masonry','Concrete','Steel')),
  roof_type TEXT NOT NULL CHECK (roof_type IN ('Asphalt','Tile','Metal','Wood','Flat')),
  year_built INTEGER NOT NULL CHECK (year_built BETWEEN 1800 AND 2100),
  sq_ft INTEGER NOT NULL CHECK (sq_ft > 0),
  stories INTEGER NOT NULL DEFAULT 1 CHECK (stories >= 1),
  flood_zone TEXT NOT NULL DEFAULT 'X' CHECK (flood_zone IN ('X','A','V')),
  protection_class INTEGER NOT NULL DEFAULT 5 CHECK (protection_class BETWEEN 1 AND 10),
  replacement_cents INTEGER NOT NULL CHECK (replacement_cents > 0),
  risk_score INTEGER NOT NULL DEFAULT 0,
  risk_tier TEXT NOT NULL DEFAULT 'Low' CHECK (risk_tier IN ('Low','Medium','High')),
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL
);
CREATE INDEX ix_property_customer ON property(customer_id);
CREATE INDEX ix_property_zip ON property(zip);

CREATE TABLE policy (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  policy_no TEXT NOT NULL UNIQUE,
  customer_id INTEGER NOT NULL REFERENCES customer(id),
  property_id INTEGER NOT NULL REFERENCES property(id),
  status TEXT NOT NULL CHECK (status IN ('Quote','Referred','Declined','Bound','Active','Cancelled','Expired','Renewed')),
  effective_date TEXT NOT NULL,
  expiration_date TEXT NOT NULL,
  term_months INTEGER NOT NULL DEFAULT 12 CHECK (term_months BETWEEN 1 AND 24),
  premium_cents INTEGER NOT NULL DEFAULT 0 CHECK (premium_cents >= 0),
  tiv_cents INTEGER NOT NULL DEFAULT 0 CHECK (tiv_cents >= 0),
  deductible_cents INTEGER NOT NULL DEFAULT 0 CHECK (deductible_cents >= 0),
  endorsement_no INTEGER NOT NULL DEFAULT 0,
  renewal_of INTEGER REFERENCES policy(id),
  cancel_date TEXT,
  cancel_reason TEXT,
  agent_code TEXT,
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL,
  created_by TEXT
);
CREATE INDEX ix_policy_customer ON policy(customer_id);
CREATE INDEX ix_policy_property ON policy(property_id);
CREATE INDEX ix_policy_status ON policy(status);
CREATE INDEX ix_policy_exp ON policy(expiration_date);

CREATE TABLE coverage (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  policy_id INTEGER NOT NULL REFERENCES policy(id),
  code TEXT NOT NULL CHECK (code IN ('DWELLING','OTHER_STRUCT','CONTENTS','LIABILITY','LOSS_OF_USE','FLOOD','WIND_HAIL')),
  limit_cents INTEGER NOT NULL CHECK (limit_cents >= 0),
  deductible_cents INTEGER NOT NULL DEFAULT 0 CHECK (deductible_cents >= 0),
  premium_cents INTEGER NOT NULL DEFAULT 0 CHECK (premium_cents >= 0),
  UNIQUE (policy_id, code)
);

CREATE TABLE rating_factor (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  factor_type TEXT NOT NULL,
  factor_key TEXT NOT NULL,
  permille INTEGER NOT NULL CHECK (permille > 0),
  updated_at TEXT,
  UNIQUE (factor_type, factor_key)
);

CREATE TABLE referral (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  policy_id INTEGER NOT NULL REFERENCES policy(id),
  reason TEXT NOT NULL,
  status TEXT NOT NULL DEFAULT 'Pending' CHECK (status IN ('Pending','Approved','Declined')),
  requested_by TEXT,
  decided_by TEXT,
  decision_note TEXT,
  created_at TEXT NOT NULL,
  decided_at TEXT
);
CREATE INDEX ix_referral_status ON referral(status);
CREATE INDEX ix_referral_policy ON referral(policy_id);

CREATE TABLE moratorium (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  state TEXT NOT NULL,
  zip_prefix TEXT,
  peril TEXT NOT NULL,
  start_date TEXT NOT NULL,
  end_date TEXT NOT NULL,
  active INTEGER NOT NULL DEFAULT 1 CHECK (active IN (0,1)),
  note TEXT
);

CREATE TABLE claim (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  claim_no TEXT NOT NULL UNIQUE,
  policy_id INTEGER NOT NULL REFERENCES policy(id),
  loss_date TEXT NOT NULL,
  reported_date TEXT NOT NULL,
  loss_type TEXT NOT NULL CHECK (loss_type IN ('Fire','Water','Wind','Hail','Theft','Liability','Flood','Other')),
  description TEXT NOT NULL,
  status TEXT NOT NULL CHECK (status IN ('Open','Under Review','Approved','Denied','Closed','Reopened')),
  assigned_to TEXT,
  fraud_score INTEGER NOT NULL DEFAULT 0,
  fraud_flag INTEGER NOT NULL DEFAULT 0 CHECK (fraud_flag IN (0,1)),
  reserve_cents INTEGER NOT NULL DEFAULT 0 CHECK (reserve_cents >= 0),
  paid_cents INTEGER NOT NULL DEFAULT 0 CHECK (paid_cents >= 0),
  recovery_cents INTEGER NOT NULL DEFAULT 0 CHECK (recovery_cents >= 0),
  closed_date TEXT,
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL
);
CREATE INDEX ix_claim_policy ON claim(policy_id);
CREATE INDEX ix_claim_status ON claim(status);
CREATE INDEX ix_claim_assigned ON claim(assigned_to);

CREATE TABLE reserve (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  claim_id INTEGER NOT NULL REFERENCES claim(id),
  reserve_type TEXT NOT NULL CHECK (reserve_type IN ('Indemnity','Expense')),
  amount_cents INTEGER NOT NULL CHECK (amount_cents >= 0),
  updated_at TEXT NOT NULL,
  UNIQUE (claim_id, reserve_type)
);

CREATE TABLE claim_payment (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  claim_id INTEGER NOT NULL REFERENCES claim(id),
  payee TEXT NOT NULL,
  payment_type TEXT NOT NULL CHECK (payment_type IN ('Indemnity','Expense','Recovery')),
  amount_cents INTEGER NOT NULL CHECK (amount_cents > 0),
  status TEXT NOT NULL CHECK (status IN ('Pending','Approved','Issued','Void')),
  requested_by TEXT,
  approved_by TEXT,
  issued_date TEXT,
  created_at TEXT NOT NULL
);
CREATE INDEX ix_cpay_claim ON claim_payment(claim_id);

CREATE TABLE claim_activity (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  claim_id INTEGER NOT NULL REFERENCES claim(id),
  ts TEXT NOT NULL,
  username TEXT,
  kind TEXT NOT NULL,
  note TEXT
);
CREATE INDEX ix_cact_claim ON claim_activity(claim_id);

CREATE TABLE invoice (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  invoice_no TEXT NOT NULL UNIQUE,
  policy_id INTEGER NOT NULL REFERENCES policy(id),
  customer_id INTEGER NOT NULL REFERENCES customer(id),
  installment_no INTEGER NOT NULL DEFAULT 1,
  installments_total INTEGER NOT NULL DEFAULT 1,
  due_date TEXT NOT NULL,
  amount_cents INTEGER NOT NULL CHECK (amount_cents > 0),
  paid_cents INTEGER NOT NULL DEFAULT 0 CHECK (paid_cents >= 0),
  status TEXT NOT NULL CHECK (status IN ('Open','Partial','Paid','Overdue','Void')),
  created_at TEXT NOT NULL
);
CREATE INDEX ix_invoice_policy ON invoice(policy_id);
CREATE INDEX ix_invoice_status ON invoice(status, due_date);

CREATE TABLE payment (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  invoice_id INTEGER NOT NULL REFERENCES invoice(id),
  kind TEXT NOT NULL CHECK (kind IN ('Payment','Refund')),
  amount_cents INTEGER NOT NULL CHECK (amount_cents > 0),
  method TEXT NOT NULL CHECK (method IN ('Check','ACH','Card','Cash')),
  reference TEXT,
  received_date TEXT NOT NULL,
  status TEXT NOT NULL CHECK (status IN ('Posted','PendingApproval','Rejected')),
  requested_by TEXT,
  approved_by TEXT,
  created_at TEXT NOT NULL
);
CREATE INDEX ix_payment_invoice ON payment(invoice_id);

CREATE TABLE commission (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  policy_id INTEGER NOT NULL REFERENCES policy(id),
  agent_code TEXT NOT NULL,
  rate_bp INTEGER NOT NULL CHECK (rate_bp BETWEEN 0 AND 10000),
  amount_cents INTEGER NOT NULL CHECK (amount_cents >= 0),
  status TEXT NOT NULL CHECK (status IN ('Earned','Paid','Reversed')),
  created_at TEXT NOT NULL
);
CREATE INDEX ix_commission_policy ON commission(policy_id);

CREATE TABLE treaty (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  name TEXT NOT NULL UNIQUE,
  kind TEXT NOT NULL CHECK (kind IN ('QuotaShare','Surplus')),
  cession_bp INTEGER NOT NULL CHECK (cession_bp BETWEEN 0 AND 10000),
  retention_cents INTEGER NOT NULL CHECK (retention_cents >= 0),
  limit_cents INTEGER NOT NULL CHECK (limit_cents >= 0),
  effective_date TEXT NOT NULL,
  expiry_date TEXT NOT NULL,
  active INTEGER NOT NULL DEFAULT 1 CHECK (active IN (0,1))
);

CREATE TABLE cession (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  treaty_id INTEGER NOT NULL REFERENCES treaty(id),
  policy_id INTEGER NOT NULL REFERENCES policy(id),
  ceded_premium_cents INTEGER NOT NULL CHECK (ceded_premium_cents >= 0),
  ceded_limit_cents INTEGER NOT NULL CHECK (ceded_limit_cents >= 0),
  created_at TEXT NOT NULL,
  UNIQUE (treaty_id, policy_id)
);

CREATE TABLE document (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  owner_type TEXT NOT NULL CHECK (owner_type IN ('Customer','Policy','Claim')),
  owner_id INTEGER NOT NULL,
  filename TEXT NOT NULL,
  stored_name TEXT NOT NULL UNIQUE,
  size_bytes INTEGER NOT NULL CHECK (size_bytes >= 0),
  mime TEXT NOT NULL,
  sha256 TEXT NOT NULL,
  uploaded_by TEXT,
  uploaded_at TEXT NOT NULL,
  note TEXT
);
CREATE INDEX ix_document_owner ON document(owner_type, owner_id);

CREATE TABLE template (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  code TEXT NOT NULL UNIQUE,
  name TEXT NOT NULL,
  subject TEXT NOT NULL,
  body TEXT NOT NULL
);

CREATE TABLE task (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  kind TEXT NOT NULL DEFAULT 'Task' CHECK (kind IN ('Task','Diary','Notification')),
  title TEXT NOT NULL,
  description TEXT,
  due_date TEXT,
  status TEXT NOT NULL DEFAULT 'Open' CHECK (status IN ('Open','Done','Cancelled')),
  priority TEXT NOT NULL DEFAULT 'Normal' CHECK (priority IN ('Low','Normal','High')),
  assigned_to TEXT,
  related_type TEXT,
  related_id INTEGER,
  created_by TEXT,
  created_at TEXT NOT NULL,
  done_at TEXT
);
CREATE INDEX ix_task_assigned ON task(assigned_to, status);
CREATE INDEX ix_task_due ON task(due_date);

CREATE TABLE job_run (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  job_name TEXT NOT NULL,
  started_at TEXT NOT NULL,
  finished_at TEXT,
  status TEXT NOT NULL CHECK (status IN ('Running','Succeeded','Failed')),
  processed INTEGER NOT NULL DEFAULT 0,
  failed INTEGER NOT NULL DEFAULT 0,
  message TEXT,
  run_by TEXT
);
CREATE INDEX ix_jobrun_name ON job_run(job_name, started_at);
