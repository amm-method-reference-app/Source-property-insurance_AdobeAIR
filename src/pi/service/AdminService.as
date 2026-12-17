package pi.service {
    import pi.core.AppError;
    import pi.core.Audit;
    import pi.core.Config;
    import pi.core.Const;
    import pi.core.Validate;
    import pi.db.Database;
    import pi.db.Schema;
    import pi.job.JobRunner;
    import pi.security.Context;
    import pi.security.Permission;

    /** Administration screens: configuration, audit and error logs, job history and the dashboard counts. */
    public class AdminService {

        /** Every setting with its stored value and its built-in default, sorted by key. */
        public static function configList(ctx:Context):Array {
            ctx.require(Permission.ADMIN);
            var defaults:Object = Config.defaults();
            var keys:Array = [];
            for (var k:String in defaults) {
                keys.push(k);
            }
            keys.sort();
            var out:Array = [];
            for (var i:int = 0; i < keys.length; i++) {
                var key:String = String(keys[i]);
                out.push({key: key, value: Config.get(ctx.db, key), defaultValue: String(defaults[key])});
            }
            return out;
        }

        /** Changes one setting. The demo marker is not editable here: only the seed tool owns it. */
        public static function configSet(ctx:Context, key:String, value:String):void {
            ctx.require(Permission.ADMIN);
            var cleanKey:String = Validate.required(key, "Setting");
            var defaults:Object = Config.defaults();
            if (!defaults.hasOwnProperty(cleanKey)) {
                throw AppError.validation("Unknown setting: " + cleanKey);
            }
            var cleanValue:String = Validate.required(value, "Value");
            ctx.db.tx(function():void {
                var oldValue:String = Config.get(ctx.db, cleanKey);
                Config.set(ctx.db, cleanKey, cleanValue);
                ctx.audit("config", cleanKey, "config.set", "OK", String(oldValue) + " -> " + cleanValue);
            });
        }

        public static function auditSearch(ctx:Context, entity:String, username:String, action:String, outcome:String,
                                           fromDate:String, toDate:String, limit:int = 0):Array {
            ctx.require(Permission.AUDIT_READ);
            return Audit.search(ctx.db, entity, username, action, outcome, fromDate, toDate, limit);
        }

        /** Newest first, so the operator sees the latest failure without scrolling. */
        public static function errorLog(ctx:Context, limit:int = 0):Array {
            ctx.require(Permission.AUDIT_READ);
            var n:int = Config.boundedLimit(ctx.db, limit);
            return ctx.db.query("SELECT id, ts, level, source, message FROM error_log ORDER BY id DESC LIMIT :n", {n: n});
        }

        /** Job history, newest first; an empty name means every job. */
        public static function jobRuns(ctx:Context, jobName:String, limit:int = 0):Array {
            ctx.require(Permission.JOB_READ);
            var n:int = Config.boundedLimit(ctx.db, limit);
            if (jobName == null || jobName == "") {
                return ctx.db.query("SELECT * FROM job_run ORDER BY id DESC LIMIT :n", {n: n});
            }
            Validate.oneOf(jobName, Const.JOB_NAMES, "Job");
            return ctx.db.query("SELECT * FROM job_run WHERE job_name = :job ORDER BY id DESC LIMIT :n", {job: jobName, n: n});
        }

        /**
         * Headline counts for the start screen, including the last run of each job. Gated on AUDIT_READ. The roles that
         * hold it (Admin and Manager) are exactly the roles that hold JOB_READ, so this matches the contract's
         * "admin, audit or job" rule without a separate branch.
         */
        public static function dashboard(ctx:Context):Object {
            ctx.require(Permission.AUDIT_READ);
            var db:Database = ctx.db;
            var lastRuns:Object = {};
            for (var i:int = 0; i < Const.JOB_NAMES.length; i++) {
                var name:String = String(Const.JOB_NAMES[i]);
                lastRuns[name] = JobRunner.lastRun(db, name);
            }
            return {
                customers: count(db, "SELECT COUNT(*) FROM customer", null),
                activePolicies: count(db, "SELECT COUNT(*) FROM policy WHERE status = :s", {s: Const.POL_ACTIVE}),
                openClaims: count(db, "SELECT COUNT(*) FROM claim WHERE status NOT IN ('Closed','Denied')", null),
                openReferrals: count(db, "SELECT COUNT(*) FROM referral WHERE status = :s", {s: Const.REF_PENDING}),
                overdueInvoices: count(db, "SELECT COUNT(*) FROM invoice WHERE status = :s", {s: Const.INV_OVERDUE}),
                myOpenTasks: count(db, "SELECT COUNT(*) FROM task WHERE assigned_to = :u AND status = :s",
                                   {u: ctx.username, s: Const.TASK_OPEN}),
                users: count(db, "SELECT COUNT(*) FROM app_user", null),
                lastRuns: lastRuns,
                dbPath: db.path,
                schemaVersion: Schema.version(db)
            };
        }

        private static function count(db:Database, sql:String, params:Object):int {
            return int(db.scalar(sql, params));
        }
    }
}
