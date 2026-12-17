package pi.service {
    import pi.core.AppError;
    import pi.core.Audit;
    import pi.core.Config;
    import pi.core.Const;
    import pi.core.DateUtil;
    import pi.core.Validate;
    import pi.db.Database;
    import pi.security.Context;
    import pi.security.Permission;

    /**
     * Tasks, diary entries and notifications. Anyone who can read customers can read tasks (every role does); creating,
     * completing and cancelling needs task.write. Jobs create tasks through addSystem, which has no ctx and audits as "scheduler".
     * list(): dueBefore is inclusive (due_date <= dueBefore); tasks without a due date never match a dueBefore filter.
     */
    public class TaskService {
        /** Entities a task may point at. The table name for the existence check comes from this fixed map, never from caller text. */
        private static const RELATED:Object = {Customer: "customer", Policy: "policy", Claim: "claim", Invoice: "invoice"};
        private static const KINDS:Array = [Const.TASK_TASK, Const.TASK_DIARY, Const.TASK_NOTIFICATION];
        private static const STATUSES:Array = [Const.TASK_OPEN, Const.TASK_DONE, Const.TASK_CANCELLED];
        private static const ORDER:String = " ORDER BY due_date IS NULL, due_date, id";

        public static function create(ctx:Context, f:Object):Number {
            ctx.require(Permission.TASK_WRITE);
            var v:Object = clean(ctx.db, f, true);
            var id:Number = 0;
            ctx.db.tx(function():void {
                id = insertTask(ctx.db, v, ctx.username);
                ctx.audit("task", id, "task.create", Audit.OK, v.kind + ": " + v.title);
            });
            return id;
        }

        public static function list(ctx:Context, assignedTo:String, status:String, kind:String, dueBefore:String, limit:int = 0):Array {
            ctx.require(Permission.CUSTOMER_READ);
            var where:Array = [];
            var p:Object = {};
            var who:String = text(assignedTo);
            if (who != "") {
                where.push("assigned_to = :who");
                p.who = who;
            }
            var st:String = text(status);
            if (st != "") {
                where.push("status = :status");
                p.status = Validate.oneOf(st, STATUSES, "Status");
            }
            var kd:String = text(kind);
            if (kd != "") {
                where.push("kind = :kind");
                p.kind = Validate.oneOf(kd, KINDS, "Kind");
            }
            var due:String = text(dueBefore);
            if (due != "") {
                where.push("due_date IS NOT NULL AND due_date <= :due");
                p.due = Validate.date(due, "Due date");
            }
            return ctx.db.query("SELECT * FROM task" + (where.length > 0 ? " WHERE " + where.join(" AND ") : "") + ORDER +
                " LIMIT " + Config.boundedLimit(ctx.db, limit), p);
        }

        public static function mine(ctx:Context):Array {
            ctx.require(Permission.CUSTOMER_READ);
            return ctx.db.query("SELECT * FROM task WHERE assigned_to = :who AND status = 'Open'" + ORDER + " LIMIT " + Config.boundedLimit(ctx.db, 0),
                {who: ctx.username});
        }

        public static function complete(ctx:Context, id:Number):void {
            ctx.require(Permission.TASK_WRITE);
            close(ctx, id, Const.TASK_DONE, "task.complete");
        }

        public static function cancel(ctx:Context, id:Number):void {
            ctx.require(Permission.TASK_WRITE);
            close(ctx, id, Const.TASK_CANCELLED, "task.cancel");
        }

        /**
         * Used by jobs and other services. Skips and returns 0 when an Open task with the same kind, title, related type and
         * related id exists, so a job that runs twice does not pile up duplicates. Returns the new task id otherwise.
         * Joins the caller's transaction when there is one, so a later failure there removes the task as well.
         */
        public static function addSystem(db:Database, kind:String, title:String, description:String, dueDate:String,
                                         assignedTo:String, relatedType:String, relatedId:Number):Number {
            var v:Object = clean(db, {kind: kind, title: title, description: description, dueDate: dueDate,
                assignedTo: assignedTo, relatedType: relatedType, relatedId: relatedId}, false);
            var sql:String = "SELECT id FROM task WHERE status = 'Open' AND kind = :kind AND title = :title";
            var p:Object = {kind: v.kind, title: v.title};
            if (v.relatedType == null) {
                sql += " AND related_type IS NULL AND related_id IS NULL";
            } else {
                sql += " AND related_type = :rt AND related_id = :rid";
                p.rt = v.relatedType;
                p.rid = v.relatedId;
            }
            if (db.one(sql, p) != null) {
                return 0;
            }
            var id:Number = 0;
            db.tx(function():void {
                id = insertTask(db, v, "scheduler");
                Audit.record(db, 0, "scheduler", "task", id, "task.system", Audit.OK, v.kind + ": " + v.title);
            });
            return id;
        }

        // ---------------------------------------------------------------- helpers

        private static function text(value:*):String {
            return value == null ? "" : Validate.trim(String(value));
        }

        /** Validates and normalizes task fields. userInput also checks that the assignee and the related row exist. */
        private static function clean(db:Database, f:Object, userInput:Boolean):Object {
            if (f == null) {
                throw AppError.validation("Task details are required.");
            }
            var out:Object = {};
            var kind:String = text(f.kind);
            out.kind = Validate.oneOf(kind == "" ? Const.TASK_TASK : kind, KINDS, "Kind");
            out.title = Validate.required(f.title, "Title");
            Validate.maxLen(out.title, 120, "Title");
            Validate.noControl(out.title, "Title");
            var desc:String = text(f.description);
            Validate.maxLen(desc, 1000, "Description");
            out.description = desc == "" ? null : desc;
            var due:String = text(f.dueDate);
            out.dueDate = due == "" ? null : Validate.date(due, "Due date");
            var prio:String = text(f.priority);
            out.priority = Validate.oneOf(prio == "" ? "Normal" : prio, Const.PRIORITIES, "Priority");

            var who:String = text(f.assignedTo);
            if (who != "" && userInput && int(db.scalar("SELECT COUNT(*) FROM app_user WHERE username = :u AND active = 1", {u: who})) == 0) {
                throw AppError.validation("The assigned user does not exist or is not active.");
            }
            out.assignedTo = who == "" ? null : who;

            var rt:String = text(f.relatedType);
            var rid:Number = Number(f.relatedId);
            var hasId:Boolean = !isNaN(rid) && rid > 0;
            out.relatedType = null;
            out.relatedId = null;
            if (rt == "" && hasId) {
                throw AppError.validation("A related type is required when a related id is given.");
            }
            if (rt != "") {
                if (!RELATED.hasOwnProperty(rt)) {
                    throw AppError.validation("Related type must be one of: Customer, Policy, Claim, Invoice.");
                }
                if (!hasId) {
                    throw AppError.validation("A related id is required when a related type is given.");
                }
                Validate.id(rid, "Related id");
                if (userInput && int(db.scalar("SELECT COUNT(*) FROM " + RELATED[rt] + " WHERE id = :id", {id: rid})) == 0) {
                    throw AppError.notFound(rt);
                }
                out.relatedType = rt;
                out.relatedId = rid;
            }
            return out;
        }

        private static function insertTask(db:Database, v:Object, createdBy:String):Number {
            return db.insert("INSERT INTO task (kind, title, description, due_date, status, priority, assigned_to, related_type, related_id, created_by, created_at) " +
                "VALUES (:kind, :title, :desc, :due, 'Open', :prio, :who, :rt, :rid, :by, :at)",
                {kind: v.kind, title: v.title, desc: v.description, due: v.dueDate, prio: v.priority, who: v.assignedTo,
                    rt: v.relatedType, rid: v.relatedId, by: createdBy, at: DateUtil.stamp()});
        }

        private static function close(ctx:Context, id:Number, newStatus:String, action:String):void {
            Validate.id(id, "Task id");
            var row:Object = ctx.db.one("SELECT id, status, title FROM task WHERE id = :id", {id: id});
            if (row == null) {
                throw AppError.notFound("Task");
            }
            if (String(row.status) != Const.TASK_OPEN) {
                throw AppError.state("Only an Open task can be changed. This task is " + row.status + ".");
            }
            ctx.db.tx(function():void {
                var changed:int = ctx.db.exec("UPDATE task SET status = :s, done_at = :at WHERE id = :id AND status = 'Open'",
                    {s: newStatus, at: newStatus == Const.TASK_DONE ? DateUtil.stamp() : null, id: id});
                if (changed == 0) {
                    throw new AppError("The task changed while you were working on it. Reload and try again.", AppError.CONFLICT);
                }
                ctx.audit("task", id, action, Audit.OK, String(row.title));
            });
        }
    }
}
