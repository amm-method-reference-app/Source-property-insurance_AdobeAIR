package pi.core {
    /** Every enumerated value stored in the database. Values must match the CHECK constraints in sql/schema.sql. */
    public class Const {
        // roles (app_user.role)
        public static const ROLE_ADMIN:String = "Admin";
        public static const ROLE_UNDERWRITER:String = "Underwriter";
        public static const ROLE_ADJUSTER:String = "Adjuster";
        public static const ROLE_BILLING:String = "Billing";
        public static const ROLE_CSR:String = "CSR";
        public static const ROLE_MANAGER:String = "Manager";
        public static const ROLE_READONLY:String = "ReadOnly";
        public static const ROLES:Array = [ROLE_ADMIN, ROLE_UNDERWRITER, ROLE_ADJUSTER, ROLE_BILLING, ROLE_CSR, ROLE_MANAGER, ROLE_READONLY];

        // customer
        public static const CUST_INDIVIDUAL:String = "Individual";
        public static const CUST_BUSINESS:String = "Business";
        public static const CUST_ACTIVE:String = "Active";
        public static const CUST_INACTIVE:String = "Inactive";

        // property
        public static const CONSTRUCTION:Array = ["Frame", "Masonry", "Concrete", "Steel"];
        public static const ROOF_TYPES:Array = ["Asphalt", "Tile", "Metal", "Wood", "Flat"];
        public static const FLOOD_ZONES:Array = ["X", "A", "V"];
        public static const TIER_LOW:String = "Low";
        public static const TIER_MEDIUM:String = "Medium";
        public static const TIER_HIGH:String = "High";

        // policy status
        public static const POL_QUOTE:String = "Quote";
        public static const POL_REFERRED:String = "Referred";
        public static const POL_DECLINED:String = "Declined";
        public static const POL_BOUND:String = "Bound";
        public static const POL_ACTIVE:String = "Active";
        public static const POL_CANCELLED:String = "Cancelled";
        public static const POL_EXPIRED:String = "Expired";
        public static const POL_RENEWED:String = "Renewed";
        public static const POLICY_STATUSES:Array = [POL_QUOTE, POL_REFERRED, POL_DECLINED, POL_BOUND, POL_ACTIVE, POL_CANCELLED, POL_EXPIRED, POL_RENEWED];

        // coverage codes
        public static const COV_DWELLING:String = "DWELLING";
        public static const COV_OTHER_STRUCT:String = "OTHER_STRUCT";
        public static const COV_CONTENTS:String = "CONTENTS";
        public static const COV_LIABILITY:String = "LIABILITY";
        public static const COV_LOSS_OF_USE:String = "LOSS_OF_USE";
        public static const COV_FLOOD:String = "FLOOD";
        public static const COV_WIND_HAIL:String = "WIND_HAIL";
        public static const COVERAGE_CODES:Array = [COV_DWELLING, COV_OTHER_STRUCT, COV_CONTENTS, COV_LIABILITY, COV_LOSS_OF_USE, COV_FLOOD, COV_WIND_HAIL];

        // referral
        public static const REF_PENDING:String = "Pending";
        public static const REF_APPROVED:String = "Approved";
        public static const REF_DECLINED:String = "Declined";

        // claim
        public static const CLM_OPEN:String = "Open";
        public static const CLM_REVIEW:String = "Under Review";
        public static const CLM_APPROVED:String = "Approved";
        public static const CLM_DENIED:String = "Denied";
        public static const CLM_CLOSED:String = "Closed";
        public static const CLM_REOPENED:String = "Reopened";
        public static const LOSS_TYPES:Array = ["Fire", "Water", "Wind", "Hail", "Theft", "Liability", "Flood", "Other"];
        public static const RES_INDEMNITY:String = "Indemnity";
        public static const RES_EXPENSE:String = "Expense";
        public static const PAY_INDEMNITY:String = "Indemnity";
        public static const PAY_EXPENSE:String = "Expense";
        public static const PAY_RECOVERY:String = "Recovery";
        public static const PAY_PENDING:String = "Pending";
        public static const PAY_APPROVED:String = "Approved";
        public static const PAY_ISSUED:String = "Issued";
        public static const PAY_VOID:String = "Void";

        // billing
        public static const INV_OPEN:String = "Open";
        public static const INV_PARTIAL:String = "Partial";
        public static const INV_PAID:String = "Paid";
        public static const INV_OVERDUE:String = "Overdue";
        public static const INV_VOID:String = "Void";
        public static const KIND_PAYMENT:String = "Payment";
        public static const KIND_REFUND:String = "Refund";
        public static const METHODS:Array = ["Check", "ACH", "Card", "Cash"];
        public static const PMT_POSTED:String = "Posted";
        public static const PMT_PENDING:String = "PendingApproval";
        public static const PMT_REJECTED:String = "Rejected";
        public static const COM_EARNED:String = "Earned";
        public static const COM_PAID:String = "Paid";
        public static const COM_REVERSED:String = "Reversed";

        // reinsurance
        public static const TREATY_QUOTA:String = "QuotaShare";
        public static const TREATY_SURPLUS:String = "Surplus";

        // documents and work
        public static const OWNER_CUSTOMER:String = "Customer";
        public static const OWNER_POLICY:String = "Policy";
        public static const OWNER_CLAIM:String = "Claim";
        public static const TASK_TASK:String = "Task";
        public static const TASK_DIARY:String = "Diary";
        public static const TASK_NOTIFICATION:String = "Notification";
        public static const TASK_OPEN:String = "Open";
        public static const TASK_DONE:String = "Done";
        public static const TASK_CANCELLED:String = "Cancelled";
        public static const PRIORITIES:Array = ["Low", "Normal", "High"];

        // jobs
        public static const JOB_RENEWAL:String = "renewal";
        public static const JOB_EXPIRATION:String = "expiration";
        public static const JOB_FRAUD:String = "fraud";
        public static const JOB_PAYMENT:String = "payment";
        public static const JOB_RESERVE:String = "reserve";
        public static const JOB_NAMES:Array = [JOB_RENEWAL, JOB_EXPIRATION, JOB_FRAUD, JOB_PAYMENT, JOB_RESERVE];
        public static const JOB_RUNNING:String = "Running";
        public static const JOB_SUCCEEDED:String = "Succeeded";
        public static const JOB_FAILED:String = "Failed";

        // typed phrases for destructive tools
        public static const PHRASE_LOAD:String = "LOAD DEMO DATA";
        public static const PHRASE_RESET:String = "DELETE DEMO DATA";
        public static const DEMO_MARKER:String = "PI-DEMO-AIR";
    }
}
