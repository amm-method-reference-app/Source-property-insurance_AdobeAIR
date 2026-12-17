package pi.test {
    import pi.core.AppError;
    import pi.core.Const;
    import pi.db.Database;
    import pi.security.Context;
    import pi.service.TaskService;

    /**
     * TaskService: create, list filters, the two closing transitions, addSystem de-duplication and rollback.
     * The fixed test clock is 2012-03-15 12:00:00. Status: Not run.
     */
    public class TaskTest extends TestCase {
        private var db:Database;
        private var csr:Context;

        override public function setUp():void {
            db = TestSupport.newDb();
            csr = TestSupport.ctxFor(db, Const.ROLE_CSR);
        }

        override public function tearDown():void {
            db.close();
        }

        private function make(title:String, extra:Object = null):Number {
            var f:Object = {title: title};
            if (extra != null) {
                for (var k:String in extra) {
                    f[k] = extra[k];
                }
            }
            return TaskService.create(csr, f);
        }

        private function status(id:Number):String {
            return String(db.scalar("SELECT status FROM task WHERE id = :id", {id: id}));
        }

        override public function register():void {
            add("create applies defaults (Task, Normal, Open), stores the creator and audits", function():void {
                var id:Number = make("Call the insured");
                var row:Object = db.one("SELECT * FROM task WHERE id = :id", {id: id});
                assertEquals(Const.TASK_TASK, String(row.kind));
                assertEquals("Normal", String(row.priority));
                assertEquals(Const.TASK_OPEN, String(row.status));
                assertEquals("t_csr", String(row.created_by));
                assertNull(row.related_type);
                assertEquals(1, TestSupport.auditCount(db, "task.create", "OK"));
            });

            add("create rejects bad input and stores nothing", function():void {
                assertThrows(function():void { make("  "); }, AppError.VALIDATION);
                assertThrows(function():void { make("x", {kind: "Reminder"}); }, AppError.VALIDATION);
                assertThrows(function():void { make("x", {priority: "Urgent"}); }, AppError.VALIDATION);
                assertThrows(function():void { make("x", {dueDate: "2012-02-30"}); }, AppError.VALIDATION);
                assertThrows(function():void { make("x", {assignedTo: "nobody"}); }, AppError.VALIDATION);
                assertThrows(function():void { make("x", {relatedType: "Claim"}); }, AppError.VALIDATION, "type without id");
                assertThrows(function():void { make("x", {relatedType: "Claim", relatedId: 77}); }, AppError.NOT_FOUND);
                assertThrows(function():void { make("x", {relatedType: "Vehicle", relatedId: 1}); }, AppError.VALIDATION);
                assertEquals(0, TestSupport.count(db, "task"));
            });

            add("a role without task.write is denied; list is open to every reader", function():void {
                var ro:Context = TestSupport.ctxFor(db, Const.ROLE_READONLY);
                assertThrows(function():void { TaskService.create(ro, {title: "x"}); }, AppError.DENIED);
                make("visible");
                assertEquals(1, TaskService.list(ro, "", "", "", "").length);
                var id:Number = make("another");
                assertThrows(function():void { TaskService.complete(ro, id); }, AppError.DENIED);
            });

            add("list filters by assignee, status, kind and an inclusive due date, ordered by due date", function():void {
                var adj:Context = TestSupport.ctxFor(db, Const.ROLE_ADJUSTER);
                var late:Number = make("late", {dueDate: "2012-03-20", assignedTo: "t_adjuster"});
                var soon:Number = make("soon", {dueDate: "2012-03-10", assignedTo: "t_adjuster", kind: Const.TASK_DIARY});
                var undated:Number = make("no date");
                var all:Array = TaskService.list(csr, "", "", "", "");
                assertEquals(3, all.length);
                assertEquals(soon, Number(all[0].id), "earliest due date first");
                assertEquals(late, Number(all[1].id));
                assertEquals(undated, Number(all[2].id), "a task without a due date sorts last");
                assertEquals(2, TaskService.list(csr, "t_adjuster", "", "", "").length);
                assertEquals(1, TaskService.list(csr, "", "", Const.TASK_DIARY, "").length);
                assertEquals(1, TaskService.list(csr, "", "", "", "2012-03-10").length, "due date equal to the bound is included");
                assertEquals(0, TaskService.list(csr, "", "", "", "2012-03-09").length);
                assertEquals(2, TaskService.mine(adj).length);
                assertEquals(0, TaskService.mine(csr).length);
                assertThrows(function():void { TaskService.list(csr, "", "Waiting", "", ""); }, AppError.VALIDATION);
            });

            add("complete and cancel only work on an Open task", function():void {
                var a:Number = make("a");
                var b:Number = make("b");
                TaskService.complete(csr, a);
                assertEquals(Const.TASK_DONE, status(a));
                assertEquals("2012-03-15 12:00:00", String(db.scalar("SELECT done_at FROM task WHERE id = :id", {id: a})));
                TaskService.cancel(csr, b);
                assertEquals(Const.TASK_CANCELLED, status(b));
                assertThrows(function():void { TaskService.complete(csr, a); }, AppError.STATE);
                assertThrows(function():void { TaskService.cancel(csr, b); }, AppError.STATE);
                assertThrows(function():void { TaskService.complete(csr, 999); }, AppError.NOT_FOUND);
                assertEquals(1, TestSupport.auditCount(db, "task.complete", "OK"));
                assertEquals(1, TestSupport.auditCount(db, "task.cancel", "OK"));
            });

            add("addSystem creates an Open task and audits as scheduler", function():void {
                var id:Number = TaskService.addSystem(db, Const.TASK_DIARY, "Check roof", "details", "2012-03-15", null, "Claim", 5);
                assertTrue(id > 0);
                var row:Object = db.one("SELECT * FROM task WHERE id = :id", {id: id});
                assertEquals("scheduler", String(row.created_by));
                assertEquals("Claim", String(row.related_type));
                assertEquals(5, int(row.related_id));
                assertEquals(1, int(db.scalar("SELECT COUNT(*) FROM audit_log WHERE action = 'task.system' AND username = 'scheduler'")));
            });

            add("addSystem skips an identical Open task, but not a different one or after the first is closed", function():void {
                assertTrue(TaskService.addSystem(db, Const.TASK_DIARY, "T", null, null, null, "Claim", 5) > 0);
                assertEquals(0, TaskService.addSystem(db, Const.TASK_DIARY, "T", "other text", "2012-04-01", "t_csr", "Claim", 5), "same key");
                assertTrue(TaskService.addSystem(db, Const.TASK_DIARY, "T", null, null, null, "Claim", 6) > 0, "other related id");
                assertTrue(TaskService.addSystem(db, Const.TASK_NOTIFICATION, "T", null, null, null, "Claim", 5) > 0, "other kind");
                assertTrue(TaskService.addSystem(db, Const.TASK_DIARY, "U", null, null, null, "Claim", 5) > 0, "other title");
                assertEquals(4, TestSupport.count(db, "task"));
                assertEquals(4, TestSupport.auditCount(db, "task.system", "OK"), "the skipped call wrote no audit row");
                var first:Number = Number(db.scalar("SELECT MIN(id) FROM task"));
                TaskService.complete(csr, first);
                assertTrue(TaskService.addSystem(db, Const.TASK_DIARY, "T", null, null, null, "Claim", 5) > 0, "closed tasks do not block");
            });

            add("addSystem without a related row de-duplicates on kind and title alone", function():void {
                assertTrue(TaskService.addSystem(db, Const.TASK_TASK, "Backup", null, null, null, null, 0) > 0);
                assertEquals(0, TaskService.addSystem(db, Const.TASK_TASK, "Backup", null, null, null, null, 0));
            });

            add("addSystem rolls back with an outer transaction and with a failed audit insert", function():void {
                assertThrows(function():void {
                    db.tx(function():void {
                        TaskService.addSystem(db, Const.TASK_DIARY, "R", null, null, null, "Claim", 1);
                        throw new AppError("later failure", AppError.DB);
                    });
                }, AppError.DB);
                assertEquals(0, TestSupport.count(db, "task"));
                db.failOnSql = "INSERT INTO audit_log";
                assertThrows(function():void {
                    TaskService.addSystem(db, Const.TASK_DIARY, "R", null, null, null, "Claim", 1);
                }, AppError.DB);
                assertEquals(0, TestSupport.count(db, "task"), "task row rolled back with the failed audit");
            });
        }
    }
}
