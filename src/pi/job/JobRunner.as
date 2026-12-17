package pi.job {
    import pi.core.AppError;
    import pi.core.Audit;
    import pi.core.Config;
    import pi.core.Const;
    import pi.core.DateUtil;
    import pi.core.Log;
    import pi.core.Validate;
    import pi.db.Database;
    import pi.security.Context;
    import pi.security.Permission;
    import pi.service.BillingService;
    import pi.service.ClaimService;
    import pi.service.FraudService;
    import pi.service.PolicyService;

    /**
     * Runs the batch jobs. Each run is recorded in job_run: the Running row is committed before the job starts, so a
     * crash or failure always leaves a row that ends in Succeeded or Failed, never a Running row that stays forever.
     * Every job is idempotent, so running one twice does no harm.
     */
    public class JobRunner {
        private static const MESSAGE_MAX:int = 500;

        /** Runs one job and returns {jobName, status, processed, failed, message}. */
        public static function run(ctx:Context, jobName:String):Object {
            ctx.require(Permission.JOB_RUN);
            var name:String = Validate.oneOf(jobName, Const.JOB_NAMES, "Job");
            var db:Database = ctx.db;
            var startedAt:String = DateUtil.stamp();
            var runId:Number = db.insert("INSERT INTO job_run (job_name, started_at, status, processed, failed, run_by) " +
                "VALUES (:job, :ts, :st, 0, 0, :by)", {job: name, ts: startedAt, st: Const.JOB_RUNNING, by: ctx.username});

            var errorsBefore:int = errorCount(db);
            var processed:int = 0;
            var status:String = Const.JOB_SUCCEEDED;
            var message:String = "";
            var threw:Boolean = false;
            try {
                processed = execute(ctx, name);
            } catch (e:Error) {
                threw = true;
                status = Const.JOB_FAILED;
                message = String(e.message).substr(0, MESSAGE_MAX);
            }
            // Counted before this run writes its own error-log line, so the figure covers the job's rows only.
            var failed:int = errorCount(db) - errorsBefore + (threw ? 1 : 0);
            if (threw) {
                Log.error(db, "JobRunner.run", name + " stopped: " + message);
            }
            db.exec("UPDATE job_run SET finished_at = :fin, status = :st, processed = :p, failed = :f, message = :m WHERE id = :id",
                {fin: DateUtil.stamp(), st: status, p: processed, f: failed, m: message, id: runId});
            ctx.audit("job", name, "job.run", threw ? Audit.FAILED : Audit.OK,
                status + ", processed " + processed + ", failed " + failed);
            return {jobName: name, status: status, processed: processed, failed: failed, message: message};
        }

        /** Runs every job in JOB_NAMES order. A job that fails is recorded and does not stop the rest. */
        public static function runAll(ctx:Context):Array {
            var out:Array = [];
            for (var i:int = 0; i < Const.JOB_NAMES.length; i++) {
                out.push(run(ctx, String(Const.JOB_NAMES[i])));
            }
            return out;
        }

        /** The newest job_run row for the job, or null when it never ran. */
        public static function lastRun(db:Database, jobName:String):Object {
            var name:String = Validate.oneOf(jobName, Const.JOB_NAMES, "Job");
            return db.one("SELECT * FROM job_run WHERE job_name = :job ORDER BY id DESC LIMIT 1", {job: name});
        }

        /** True when the job never ran, or its last start is at least JOB_INTERVAL_MINUTES ago. */
        public static function isDue(db:Database, jobName:String):Boolean {
            var last:Object = lastRun(db, jobName);
            if (last == null) {
                return true;
            }
            var elapsed:Number = DateUtil.minutesBetween(String(last.started_at), DateUtil.stamp());
            return elapsed >= Config.getInt(db, Config.JOB_INTERVAL_MINUTES);
        }

        /** Maps each job to the batch hooks it runs. The unknown-name case cannot happen here: run() validates first. */
        private static function execute(ctx:Context, name:String):int {
            if (name == Const.JOB_RENEWAL) {
                return PolicyService.renewDue(ctx);
            }
            if (name == Const.JOB_EXPIRATION) {
                return PolicyService.activateDue(ctx) + PolicyService.expireDue(ctx);
            }
            if (name == Const.JOB_FRAUD) {
                return FraudService.rescoreOpen(ctx);
            }
            if (name == Const.JOB_PAYMENT) {
                return ClaimService.issueApprovedPayments(ctx) + BillingService.markOverdue(ctx);
            }
            if (name == Const.JOB_RESERVE) {
                return ClaimService.flagStaleReserves(ctx);
            }
            throw AppError.validation("Unknown job: " + name);
        }

        private static function errorCount(db:Database):int {
            return int(db.scalar("SELECT COUNT(*) FROM error_log WHERE level = 'ERROR'"));
        }
    }
}
