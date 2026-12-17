package pi.security {
    import pi.core.Const;

    /** Permission names and the role matrix. The matrix is the single source of truth; UI menus read it too. */
    public class Permission {
        public static const CUSTOMER_READ:String = "customer.read";
        public static const CUSTOMER_WRITE:String = "customer.write";
        public static const POLICY_READ:String = "policy.read";
        public static const POLICY_WRITE:String = "policy.write";
        public static const POLICY_BIND:String = "policy.bind";
        public static const REFERRAL_DECIDE:String = "referral.decide";
        public static const RATING_ADMIN:String = "rating.admin";
        public static const CLAIM_READ:String = "claim.read";
        public static const CLAIM_WRITE:String = "claim.write";
        public static const CLAIM_RESERVE:String = "claim.reserve";
        public static const CLAIM_PAY:String = "claim.pay";
        public static const CLAIM_PAY_APPROVE:String = "claim.pay.approve";
        public static const CLAIM_FRAUD:String = "claim.fraud";
        public static const BILLING_READ:String = "billing.read";
        public static const BILLING_WRITE:String = "billing.write";
        public static const REFUND_APPROVE:String = "billing.refund.approve";
        public static const REINSURANCE:String = "reinsurance.manage";
        public static const DOCUMENT_READ:String = "document.read";
        public static const DOCUMENT_WRITE:String = "document.write";
        public static const TASK_WRITE:String = "task.write";
        public static const REPORT_RUN:String = "report.run";
        public static const ADMIN:String = "admin.manage";
        public static const AUDIT_READ:String = "audit.read";
        public static const JOB_RUN:String = "job.run";
        public static const JOB_READ:String = "job.read";

        public static const ALL:Array = [
            CUSTOMER_READ, CUSTOMER_WRITE, POLICY_READ, POLICY_WRITE, POLICY_BIND, REFERRAL_DECIDE, RATING_ADMIN,
            CLAIM_READ, CLAIM_WRITE, CLAIM_RESERVE, CLAIM_PAY, CLAIM_PAY_APPROVE, CLAIM_FRAUD,
            BILLING_READ, BILLING_WRITE, REFUND_APPROVE, REINSURANCE, DOCUMENT_READ, DOCUMENT_WRITE, TASK_WRITE,
            REPORT_RUN, ADMIN, AUDIT_READ, JOB_RUN, JOB_READ
        ];

        private static var _matrix:Object = null;

        private static function build():Object {
            var m:Object = {};
            m[Const.ROLE_ADMIN] = ALL.concat();
            m[Const.ROLE_MANAGER] = [
                CUSTOMER_READ, POLICY_READ, REFERRAL_DECIDE, CLAIM_READ, CLAIM_PAY_APPROVE, CLAIM_RESERVE, CLAIM_FRAUD,
                BILLING_READ, REFUND_APPROVE, DOCUMENT_READ, TASK_WRITE, REPORT_RUN, AUDIT_READ, JOB_READ
            ];
            m[Const.ROLE_UNDERWRITER] = [
                CUSTOMER_READ, CUSTOMER_WRITE, POLICY_READ, POLICY_WRITE, POLICY_BIND, REFERRAL_DECIDE, RATING_ADMIN,
                CLAIM_READ, BILLING_READ, REINSURANCE, DOCUMENT_READ, DOCUMENT_WRITE, TASK_WRITE, REPORT_RUN
            ];
            m[Const.ROLE_ADJUSTER] = [
                CUSTOMER_READ, POLICY_READ, CLAIM_READ, CLAIM_WRITE, CLAIM_RESERVE, CLAIM_PAY, CLAIM_FRAUD,
                DOCUMENT_READ, DOCUMENT_WRITE, TASK_WRITE, REPORT_RUN
            ];
            m[Const.ROLE_BILLING] = [
                CUSTOMER_READ, POLICY_READ, CLAIM_READ, BILLING_READ, BILLING_WRITE, DOCUMENT_READ, TASK_WRITE, REPORT_RUN
            ];
            m[Const.ROLE_CSR] = [
                CUSTOMER_READ, CUSTOMER_WRITE, POLICY_READ, POLICY_WRITE, CLAIM_READ, CLAIM_WRITE, BILLING_READ,
                DOCUMENT_READ, DOCUMENT_WRITE, TASK_WRITE
            ];
            m[Const.ROLE_READONLY] = [
                CUSTOMER_READ, POLICY_READ, CLAIM_READ, BILLING_READ, DOCUMENT_READ, REPORT_RUN
            ];
            return m;
        }

        public static function permissionsFor(role:String):Array {
            if (_matrix == null) {
                _matrix = build();
            }
            return _matrix.hasOwnProperty(role) ? (_matrix[role] as Array) : [];
        }

        public static function roleHas(role:String, permission:String):Boolean {
            return permissionsFor(role).indexOf(permission) >= 0;
        }
    }
}
