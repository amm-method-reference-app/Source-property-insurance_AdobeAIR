# Build contract for the service slices (binding)

Status of everything described here: **Not run**. There is no Flex SDK, AIR SDK, Java or SQLite on the build machine, so
nothing can be compiled or executed. Each slice author reads its code the way a compiler would and records constructs it is
unsure about. Node.js exists on the machine but only for tooling (schema generation, line counts, static cross-checks).

Target stack (a sample design, versions unverified): Adobe AIR 2.x desktop runtime, ActionScript 3, Flex 3.5-style MXML
(`xmlns:mx="http://www.adobe.com/2006/mxml"`), AIR's built-in SQLite through `flash.data` in **synchronous** mode.

## 1. Existing foundation (read these files before writing; do not change their signatures)

`src/pi/core`: `AppError`, `Const`, `Money`, `Clock`, `DateUtil`, `Validate`, `Csv`, `Log`, `Config`, `Audit`, `Ref`
`src/pi/db`: `Database`, `Schema`, `SchemaSql` (generated; never edit)
`src/pi/security`: `Permission`, `Session`, `Context`, `PasswordHasher`, `Sha256`, `AuthService`
`src/pi/test`: `TestCase`, `TestFailure`, `TestRunner`, `TestSupport`
`sql/schema.sql` is the single source of truth for tables and columns. **Column names used in SQL must exist in it.**
If a slice truly needs a schema change, do NOT edit `sql/schema.sql`; write the request at the end of your report.

### Conventions

* One public class per file, file name = class name, `package pi.service { ... }` for services, `package pi.job` for jobs.
* Money: integer cents held in `Number`. Never floats for money. Percent as basis points (bp, 10000 = 100%), factors as
  permille (1000 = 1.000). Use `Money.mulBp`, `Money.mulPermille`, `Money.split`.
* Dates: `yyyy-MM-dd`; timestamps `yyyy-MM-dd HH:mm:ss` UTC. "Now" only from `DateUtil.today()` / `DateUtil.stamp()`
  (they use `Clock`). Never `new Date()` in services.
* SQL: named parameters only (`:name`, object `{name: value}`); never concatenate user text into SQL. `LIKE` with
  `Database.likeEscape` and `ESCAPE '\'`. `LIMIT` is built from `Config.boundedLimit(db, limit)`, which is an int.
* Rows are plain Objects keyed by column name (e.g. `row.premium_cents`). Cast on read: `Number(row.id)`, `String(row.status)`, `int(row.active)`.
* Every public service method takes `ctx:Context` first and calls `ctx.require(Permission.X)` FIRST. Reads need the matching
  `*_READ` permission. Mutations run inside `ctx.db.tx(function():void { ... })`, call `ctx.audit(entity, id, action, "OK", detail)`
  inside the transaction, and rethrow errors (never swallow inside a tx).
* Validation failures: `throw AppError.validation(...)`; missing row: `AppError.notFound("Policy")`; illegal state transition:
  `AppError.state(...)`; duplicates / optimistic conflicts: `new AppError(msg, AppError.CONFLICT)`; limits: `AppError.LIMIT`.
  Messages are user-visible: no SQL, no stack, no passwords/hashes.
* **Internal hook methods** (marked HOOK below) are called by another service after that service has already checked its own
  permission. They take `ctx` but do not call `require()`. The UI must never call a HOOK. They must still audit.
* Searches: `limit:int = 0` means "use the configured limit" via `Config.boundedLimit`.
* Mutating methods return the new id (`Number`) for creates, otherwise `void`, unless stated.
* Do not use `Vector` or other types newer than Flash Player 10 / AIR 2. Use `Array` and plain `Object`. Do not use
  `Dictionary` unless needed. Variables are function-scoped in AS3 (no block scope): use distinct names, never redeclare the
  same `var` twice in one function, and never capture a loop variable in a closure that runs later.
* Avoid identifiers that are reserved or risky in AS3: `namespace`, `include`, `use`, `in`, `is`, `as`, `package`, `default`,
  `native`, `final`, `override`, `dynamic`, `internal`, `to`, `each`, `with`, `delete`, `new`, `class`, `interface`.
* Comments explain *why*, not *what*. No padding, no duplicated code, no dead code, no TODO placeholders.
* Never claim a test passed. Expected values in tests are worked out by hand; show the arithmetic in a short comment.

### Tests

Each slice also writes test suites in `src/pi/test/`. A suite is a class extending `TestCase`:

```actionscript
package pi.test {
    public class PolicyTest extends TestCase {
        private var db:Database;
        override public function setUp():void { db = TestSupport.newDb(); }
        override public function tearDown():void { db.close(); }
        override public function register():void {
            add("bind creates invoices", function():void { ... });
        }
    }
}
```

Use `TestSupport.newDb()` (in-memory DB, real schema, fixed clock 2012-03-15 12:00:00, 2 password iterations),
`TestSupport.ctxFor(db, Const.ROLE_X)`, `TestSupport.count`, `TestSupport.auditCount`. Each slice also provides one class
`pi.test.Suites<Slice>` (SuitesA, SuitesB, SuitesC, SuitesD) with `public static function all():Array` returning one instance of each of
its suites. Cover: valid input, invalid input, every status transition (allowed and refused), authorization denial for at
least one role per protected method family, audit rows, and rollback via `db.failOnSql = "text of a later statement"` followed
by a count showing no partial rows. Include money edge cases (rounding, last installment absorbing remainder) with
hand-computed expected values.

## 2. Service APIs (names and signatures are binding; add private helpers freely)

Every public method of every class in `pi.service` and `pi.job` is `public static` (stateless services; callers write
`PolicyService.bind(ctx, ...)`). The word "static" on some signatures below only marks methods that take `db` instead of `ctx`.
Exception: `JobScheduler` is an instance class.

### Slice A: customers, properties, rating, policies, underwriting (package `pi.service`)

**CustomerService** (`customer.read` / `customer.write`)
`search(ctx, text:String, custType:String, status:String, limit:int = 0):Array` (text matches name, org, email, ref, phone)
`get(ctx, id:Number):Object`; `create(ctx, f:Object):Number`; `update(ctx, id:Number, f:Object):void`;
`setStatus(ctx, id:Number, status:String):void` (Inactive refused while the customer has Active/Bound policies);
`findDuplicates(ctx, f:Object):Array`; `policiesOf(ctx, id:Number):Array`; `history(ctx, id:Number):Array` (audit rows, newest first).
`f` keys: `custType, firstName, lastName, orgName, email, phone, dob, address1, city, state, zip, allowDuplicate:Boolean`.
Individual needs first+last name and a dob making them 18 or older; Business needs orgName. `create` refuses duplicates (same
email, or same name+zip) with `CONFLICT` unless `f.allowDuplicate === true`. Ref via `Ref.next(db, Ref.CUSTOMER)`.

**PropertyService** (`customer.read` / `customer.write`)
`listForCustomer(ctx, customerId:Number):Array`; `get(ctx, id:Number):Object`; `create(ctx, customerId:Number, f:Object):Number`;
`update(ctx, id:Number, f:Object):void`. `f` keys: `address1, city, state, zip, construction, roofType, yearBuilt, sqFt, stories,
floodZone, protectionClass, replacementCents`. `risk_score`/`risk_tier` are computed by `RatingService`, never taken from input.

**RatingService** (`rating.admin` for writes; reads need `policy.read`)
`static seedDefaults(db:Database):void` (idempotent; inserts default `rating_factor` rows; called by the first-run/seed path and tests)
`static factorPermille(db, factorType:String, key:String):int` (default 1000 if missing)
`static riskScore(db, property:Object):int` (0..100, `property` uses column names `construction, roof_type, year_built, flood_zone, protection_class`)
`static riskTier(score:int):String` (`Const.TIER_*`: <40 Low, 40..69 Medium, >=70 High)
`static worksheet(db, property:Object, coverages:Array, termMonths:int):Object` where each coverage is `{code, limitCents, deductibleCents}`;
returns `{coverages:[{code, limitCents, deductibleCents, premiumCents}], premiumCents, tivCents, deductibleCents, riskScore, riskTier}`.
Premium per coverage = base rate (permille of limit, per code) x construction x roof x flood x protection x age factors
x term/12, rounded half-up once per coverage; total is the sum of the rounded coverage premiums. Document the exact formula in the class header.
`factors(ctx):Array`; `setFactor(ctx, factorType:String, key:String, permille:int):void` (permille 1..5000, audited).

**PolicyService** (`policy.read`, `policy.write`, `policy.bind`)
`search(ctx, text:String, status:String, customerId:Number = 0, limit:int = 0):Array`; `get(ctx, id):Object`; `coverages(ctx, id):Array`;
`static canTransition(from:String, to:String):Boolean` (the single transition table; tests cover every pair)
`createQuote(ctx, propertyId:Number, effectiveDate:String, termMonths:int, coverages:Array, agentCode:String):Number` (status Quote; premium from worksheet; DWELLING coverage mandatory; effective date not more than 90 days in the past; expiration = `DateUtil.addMonths(effective, term)`)
`requote(ctx, id:Number, coverages:Array):void` (Quote only)
`submit(ctx, id:Number):String` (Quote only; runs `UnderwritingService.needsReferral`; when a reason exists inserts a `referral` row and sets status Referred; returns the new status)
`bind(ctx, id:Number, installments:int):void` (`policy.bind`; status Quote with no referral needed, or with an Approved referral; refuses when `UnderwritingService.moratoriumApplies`; sets Active when effective date <= today else Bound; then HOOKs `BillingService.createInstallments`, `BillingService.accrueCommission`, `ReinsuranceService.cede`; when `renewal_of` is set marks the original Renewed; all in one transaction)
`endorse(ctx, id:Number, coverages:Array, effectiveDate:String):void` (Active or Bound; endorsement_no + 1; pro-rata premium difference from effectiveDate to expiration, rounded; HOOK `BillingService.applyPremiumChange(ctx, policyId, deltaCents)`; effective date must lie inside the term)
`cancel(ctx, id:Number, cancelDate:String, reason:String):void` (Active or Bound; reason required; return premium pro-rata by days remaining; HOOKs `BillingService.applyPremiumChange` (negative), `BillingService.reverseCommission`, `ReinsuranceService.reverse`)
`reinstate(ctx, id:Number):void` (Cancelled only, within `REINSTATE_WINDOW_DAYS` of `cancel_date`; clears cancel fields; re-applies the premium change and commission)
`renew(ctx, id:Number):Number` (Active policy within `RENEWAL_LEAD_DAYS` of expiration with no renewal yet; creates a new Quote starting the day of expiration, same coverages re-rated, `renewal_of` set)
HOOKs for jobs (no require): `renewDue(ctx):int`, `expireDue(ctx):int` (Active with `expiration_date < today` becomes Expired, unless a Renewed marker applies), `activateDue(ctx):int` (Bound with effective date <= today becomes Active). Each returns the number processed and continues past a bad row, counting failures via `Log.error`.

**UnderwritingService** (`policy.read`, `referral.decide`, `rating.admin`)
`static needsReferral(db, policy:Object, property:Object):String` (reason text or null: TIV > `REFERRAL_TIV_CENTS`, risk score >= `REFERRAL_RISK`, or flood zone V)
`static moratoriumApplies(db, state:String, zip:String, date:String):Object` (matching active moratorium row or null; matches by state and optional `zip_prefix`, date inside start..end)
`referrals(ctx, status:String):Array` (joined with policy_no and customer name); `decide(ctx, referralId:Number, approve:Boolean, note:String):void` (note required when declining; decider must not be the requester; approve sets the policy back to Quote, decline sets Declined)
`moratoria(ctx):Array`; `addMoratorium(ctx, state:String, zipPrefix:String, peril:String, startDate:String, endDate:String, note:String):Number`; `setMoratoriumActive(ctx, id:Number, active:Boolean):void`.

### Slice B: claims (package `pi.service`)

**FraudService**
`static evaluate(db, claim:Object, policy:Object):Object` returns `{score:int 0..100, reasons:Array}` (rules: loss within 30 days of effective date, report more than 30 days after loss, Theft/Fire loss type, 2+ prior claims on the policy or customer in the last 12 months, reserve above 50% of TIV). Pure rules plus reads only.
HOOK `static rescore(ctx, claimId:Number):Object` (writes `fraud_score`, sets `fraud_flag = 1` when the score >= `FRAUD_THRESHOLD`, never clears an existing flag, adds a claim_activity row when the flag is newly raised; returns the evaluate result)
HOOK `static rescoreOpen(ctx):int` (every claim not Closed/Denied; returns the count processed)

**ClaimService** (`claim.read`, `claim.write`, `claim.reserve`, `claim.pay`, `claim.pay.approve`, `claim.fraud`)
`search(ctx, text:String, status:String, assignedTo:String, policyId:Number = 0, limit:int = 0):Array`; `get(ctx, id):Object`;
`activity(ctx, id):Array`; `reserves(ctx, id):Array`; `payments(ctx, id):Array`
`static canTransition(from:String, to:String):Boolean`
`fnol(ctx, f:Object):Number` (keys `policyId, lossDate, lossType, description`; policy must be Active, or Cancelled/Expired with the loss date inside the covered period; loss date not in the future and not before the effective date; status Open; assigns `Ref.CLAIM` number; runs `FraudService.rescore`; first activity row)
`assign(ctx, id:Number, username:String):void` (user must exist and be active)
`addNote(ctx, id:Number, note:String):void`
`setReserve(ctx, claimId:Number, reserveType:String, amountCents:Number):void` (`claim.reserve`; upserts the `reserve` row; claim not Closed/Denied; claim.reserve_cents = sum of both reserve types; reserve may not drop below what is already paid or pending for that type; an increase above 50% of the policy TIV needs `claim.pay.approve`)
`review(ctx, id)`, `approve(ctx, id)` (needs an Indemnity reserve > 0), `deny(ctx, id, reason)`, `close(ctx, id)` (refused while any payment is Pending or Approved; sets `closed_date`, zeroes both reserves), `reopen(ctx, id, reason)` (Closed or Denied only)
`requestPayment(ctx, claimId:Number, payee:String, paymentType:String, amountCents:Number):Number` (`claim.pay`; types Indemnity/Expense only; Indemnity needs claim status Approved; the amount may not exceed the remaining reserve for that type; amount above `CLAIM_PAY_APPROVAL_CENTS` is created Pending, otherwise Approved)
`approvePayment(ctx, paymentId:Number):void` (`claim.pay.approve`; Pending only; approver must differ from `requested_by`); `rejectPayment` is `voidPayment(ctx, paymentId, reason)` (Pending/Approved to Void)
`issuePayment(ctx, paymentId:Number):void` (`claim.pay`; Approved only; sets Issued, `issued_date`, adds to `claim.paid_cents`; paid never exceeds reserve)
`recordRecovery(ctx, claimId:Number, source:String, amountCents:Number):Number` (subrogation; `claim.pay`; inserts a claim_payment of type Recovery with status Issued; adds to `claim.recovery_cents`; total recoveries may not exceed total paid)
`fraudReview(ctx, claimId:Number, flag:Boolean, note:String):void` (`claim.fraud`; note required; audited)
`netIncurred(ctx, claimId:Number):Number` (paid + outstanding reserve - recovery, never below 0)
HOOKs for jobs (no require): `issueApprovedPayments(ctx):int`, `flagStaleReserves(ctx):int` (open claims whose `updated_at` is older than `STALE_RESERVE_DAYS` and whose reserve > 0 get one Diary task via `TaskService.addSystem`, no duplicates).

### Slice C: billing and reinsurance (package `pi.service`)

**BillingService** (`billing.read`, `billing.write`, `billing.refund.approve`)
`searchInvoices(ctx, text:String, status:String, policyId:Number = 0, limit:int = 0):Array`; `getInvoice(ctx, id):Object`; `payments(ctx, invoiceId):Array`
`balance(ctx, policyId:Number):Object` returns `{billedCents, paidCents, outstandingCents}` (refunds subtract from paid)
`recordPayment(ctx, invoiceId:Number, amountCents:Number, method:String, reference:String, receivedDate:String):Number` (`billing.write`; amount > 0 and <= outstanding; invoice not Void; updates `paid_cents` and status Open/Partial/Paid; date not in the future)
`requestRefund(ctx, invoiceId:Number, amountCents:Number, method:String, reason:String):Number` (`billing.write`; amount <= paid; amount >= `REFUND_APPROVAL_CENTS` is stored PendingApproval and does not move money yet, otherwise Posted and applied at once)
`approveRefund(ctx, paymentId:Number):void` / `rejectRefund(ctx, paymentId:Number, reason:String):void` (`billing.refund.approve`; approver must differ from requester)
`voidInvoice(ctx, invoiceId:Number, reason:String):void` (only when `paid_cents = 0`)
`commissions(ctx, policyId:Number = 0, agentCode:String = ""):Array`; `payCommission(ctx, id:Number):void` (`billing.write`; Earned to Paid)
`agingReport(ctx):Array` (buckets 0-30, 31-60, 61-90, 90+ days past due by outstanding cents)
HOOKs (no require): `createInstallments(ctx, policyId:Number, installments:int):Array` (1..`MAX_INSTALLMENTS`; `Money.split(premium, n)` so the last installment absorbs the remainder; due dates monthly from the effective date via `DateUtil.addMonths`; refuses when the policy already has invoices; invoice numbers via `Ref.next(db, Ref.INVOICE)`; returns the invoice ids)
`applyPremiumChange(ctx, policyId:Number, deltaCents:Number):void` (positive: one new invoice due today; negative: reduces unpaid amounts from the last open invoice backwards, marks an invoice that falls to its paid amount Paid, and records any part that cannot be absorbed as a Posted Refund payment row against the latest invoice with `reference = "return premium"` only when the customer has overpaid)
`accrueCommission(ctx, policyId:Number):void` (agent code from the policy; rate `COMMISSION_RATE_BP`; `Money.mulBp`; idempotent per policy)
`reverseCommission(ctx, policyId:Number):void` (Earned to Reversed)
`markOverdue(ctx):int` (Open/Partial invoices past due become Overdue; one Notification task per newly overdue invoice via `TaskService.addSystem`)

**ReinsuranceService** (`reinsurance.manage`; reads need `policy.read`)
`treaties(ctx):Array`; `createTreaty(ctx, f:Object):Number` (keys `name, kind, cessionBp, retentionCents, limitCents, effectiveDate, expiryDate`; names unique; expiry after effective); `setTreatyActive(ctx, id:Number, active:Boolean):void`
`cessionsFor(ctx, policyId:Number):Array`; `treatySummary(ctx, treatyId:Number):Object` (`{policies, cededPremiumCents, cededLimitCents}`)
HOOKs (no require): `cede(ctx, policyId:Number):void` (first active treaty whose dates cover the policy's effective date; QuotaShare: ceded premium = `Money.mulBp(premium, cession_bp)`, ceded limit = `Money.mulBp(tiv, cession_bp)`; Surplus: share = the part of TIV between retention and retention+limit divided by TIV, applied to premium and limit with `Money.round`; idempotent per (treaty, policy); no treaty is not an error) and `reverse(ctx, policyId:Number):void` (deletes the cession rows for the policy).

### Slice D: documents, tasks, templates, reports, admin, jobs, seed (packages `pi.service`, `pi.job`)

**DocumentService** (`document.read` / `document.write`)
`list(ctx, ownerType:String, ownerId:Number):Array`; `storeBytes(ctx, ownerType:String, ownerId:Number, filename:String, bytes:ByteArray, dir:File, note:String):Number`; `upload(ctx, ownerType, ownerId, source:File, dir:File, note):Number` (reads the file and calls storeBytes); `readBytes(ctx, id:Number, dir:File):ByteArray` (re-checks the stored sha256 and throws CONFLICT on mismatch); `remove(ctx, id:Number, dir:File):void`.
Rules: extension whitelist pdf, txt, csv, png, jpg; size <= `MAX_DOC_KB` KB and > 0; owner must exist; the display filename is stripped of path parts and control characters; the **stored** name is generated (`DOC-` + `Ref`-style counter + the extension) so user text never reaches a path; SHA-256 via `Sha256`; if the DB insert fails the file is deleted.

**TemplateService** (`document.read` / `admin.manage` for edits)
`list(ctx):Array`; `get(ctx, code:String):Object`; `save(ctx, code, name, subject, body):void` (admin); `render(ctx, code:String, vars:Object):Object` returns `{subject, body}` replacing `{{key}}` tokens (unknown tokens left visible and listed in `missing:Array`); `generateLetter(ctx, code, ownerType, ownerId, vars, dir:File):Number` (renders and stores as a txt document). `static seedDefaults(db):void` inserts 5 default templates (idempotent).

**TaskService** (`task.write`; reads need any of `customer.read`)
`create(ctx, f:Object):Number` (keys `kind, title, description, dueDate, priority, assignedTo, relatedType, relatedId`); `list(ctx, assignedTo:String, status:String, kind:String, dueBefore:String, limit:int = 0):Array`; `complete(ctx, id:Number):void`; `cancel(ctx, id:Number):void`; `mine(ctx):Array`.
`static addSystem(db:Database, kind:String, title:String, description:String, dueDate:String, assignedTo:String, relatedType:String, relatedId:Number):Number` (used by jobs; skips and returns 0 when an Open task with the same kind/title/relatedType/relatedId exists; no ctx, audits as "scheduler").

**ReportService** (`report.run`)
`policyReport(ctx, f:Object):Object`, `claimsReport(ctx, f:Object):Object`, `billingReport(ctx, f:Object):Object`, `operationalReport(ctx, f:Object):Object`. Filters are optional keys per report (status, fromDate, toDate, state, lossType, assignedTo). Each returns
`{title:String, generatedAt:String, headers:Array, rows:Array (of Array), totalsText:String, empty:Boolean}` and money columns are formatted with `Money.fmt` for display but a parallel `csvRows` Array holds `Money.plain` text. `static toCsv(report:Object):String` uses `Csv.table` (formula-prefix protection already inside `Csv.field`). `exportCsv(ctx, report:Object, file:File):void` (writes UTF-8, refuses an existing file name that is a directory).

**AdminService** (`admin.manage`, `audit.read`, `job.read`)
`configList(ctx):Array` (`[{key, value, defaultValue}]`); `configSet(ctx, key:String, value:String):void` (validated, audited with old and new value); `auditSearch(ctx, entity, username, action, outcome, fromDate, toDate, limit):Array`; `errorLog(ctx, limit:int = 0):Array`; `jobRuns(ctx, jobName:String, limit:int = 0):Array`; `dashboard(ctx):Object` (counts of customers, active policies, open claims, open referrals, overdue invoices, open tasks for the user, last run per job, db path, schema version).

**pi.job.JobRunner** (`job.run`)
`static run(ctx, jobName:String):Object` returns `{jobName, status, processed, failed, message}`; inserts a `job_run` row Running, calls the job, updates to Succeeded/Failed with counts, and always logs; a failing job never leaves a Running row behind; an unknown name is a VALIDATION error. `static runAll(ctx):Array`; `static lastRun(db, jobName):Object`; `static isDue(db, jobName:String):Boolean` (by `JOB_INTERVAL_MINUTES`).
Jobs map: `renewal` = `PolicyService.renewDue`; `expiration` = `PolicyService.activateDue` + `PolicyService.expireDue`; `fraud` = `FraudService.rescoreOpen`; `payment` = `ClaimService.issueApprovedPayments` + `BillingService.markOverdue`; `reserve` = `ClaimService.flagStaleReserves`. Jobs are idempotent: a second run on the same day processes nothing new.
**pi.job.JobScheduler**: wraps a `flash.utils.Timer` (period 60 s); on each tick runs every job where `JobRunner.isDue` using `Session.system()`; `start(db)`, `stop()`, `running:Boolean`; it only runs while the application is open (recorded as a limitation).

**pi.service.SeedService** (`admin.manage`)
`static load(ctx, phrase:String, demoPassword:String):Object` returns real counts `{customers, properties, policies, claims, invoices, payments, users, tasks, documentsMetadata}` measured by `SELECT COUNT(*)` after loading. Refuses: wrong phrase (`Const.PHRASE_LOAD`), `db.path` neither `:memory:` nor ending in the literal file name `pi-demo.db` (do not import `pi.app` into services), a non-empty `customer` table, a weak demo password (`AuthService.checkPasswordRules`). Creates 9 extra demo users (one per role plus second adjuster, underwriter and billing user; usernames like `demo.underwriter`) with the password the operator typed; the password is never stored anywhere else, never written to a file and never logged. Writes `app_config` `DEMO_MARKER` = `Const.DEMO_MARKER`. Data volume **targets** (not results): 100 customers, 150 policies, 500+ related operational records. A deterministic generator (`pi.service.SeedRandom`, a small LCG in its own file) makes the data repeatable. Go through the real services (`createQuote`, `bind`, `fnol`, `setReserve`, `requestPayment`, `recordPayment` ...) using temporary contexts so the data obeys the same rules; wrap each record in its own try/catch counting skipped rows into the returned object as `skipped`. Seeds rating factors, templates and two treaties first.
`static reset(ctx, phrase:String):Object`: refuses unless `Const.PHRASE_RESET` typed exactly, `app_config` `DEMO_MARKER` equals `Const.DEMO_MARKER` and the path check passes; deletes all business rows in child-before-parent order inside one transaction while keeping `app_config` schema_version, the typed marker, and the calling admin user; returns counts deleted per table.

## 3. Error budget and honesty rules for slice authors

* No placeholder bodies, no fake success. If a rule cannot be implemented, say so in the report.
* Treat every `flash.*` / `mx.*` call as unverified; list the ones you used in your report (class and method).
* Final report per slice (short, plain): files written with approximate code-line counts; public API deviations from this contract
  (there should be none); constructs you are unsure compile; rules you could not test; requested schema changes.
* Line budgets (non-blank, non-comment code lines, not goals to pad up to): Slice A ~1,700 app + ~1,000 test; Slice B ~1,100 + ~800;
  Slice C ~1,000 + ~700; Slice D ~1,500 + ~700. Finish the functionality first; if you are under budget that is fine, if the budget would
  force padding, stop and report.

## 4. Desktop UI contract (Slices E and F; package `pi.ui` plus MXML in `src/pi/ui/`)

Existing UI foundation: `pi.app.AppModel` (db, session, `ctx`, `can(permission)`, `connect()`, `signIn`, `signOut`, `needsFirstAdmin`,
`documentDir`) and `pi.app.UiUtil` (`guarded(key, fn, model)` duplicate-submit guard that also shows errors, `confirm`, `info`,
`showError`, `moneyLabel(field)`, `parseMoney`, `str`). Read both files first.

* Flex 3.5-style MXML using `mx:` components only (`mx:WindowedApplication` for the shell, `mx:VBox`, `mx:HBox`, `mx:Form`, `mx:FormItem`,
  `mx:TextInput`, `mx:ComboBox`, `mx:DataGrid`, `mx:DateField`, `mx:Button`, `mx:TabNavigator`, `mx:ViewStack`, `mx:TitleWindow` via `PopUpManager`, `mx:Alert`).
  Namespace `xmlns:mx="http://www.adobe.com/2006/mxml"`. Views are `mx:VBox` components in `src/pi/ui/<Area>View.mxml`, each with
  `public var model:AppModel;` and `public function refresh():void` that the shell calls when the view is shown.
* A view contains **no business rules and no SQL**. Every button handler calls a service method from the contract inside
  `UiUtil.guarded("<view>.<action>", function():void {...}, model)` and the Button is disabled while the action runs.
* Every action button is wired to a real service call. No placeholder buttons, no fake success text. If a contract method has no UI, say so in the report.
* Hide or disable controls the role cannot use with `model.can(Permission.X)` (convenience only; the service re-checks).
* Layout fits 1024 x 768. Set `tabIndex` on form fields in reading order; Enter in a search box triggers the search; DataGrid `doubleClick` opens detail.
* Empty result sets show a visible "No records found." label. Money is shown with `Money.fmt` and entered as text parsed by `UiUtil.parseMoney`.
* Dates are entered in `mx:DateField` with `formatString="YYYY-MM-DD"` and read as text via `DateUtil.format(date)`; do not store `Date` objects.
* Mark in a header comment of each MXML file the constructs written from memory (component properties, event names, formatString letters).
