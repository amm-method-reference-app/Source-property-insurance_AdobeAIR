package pi.db {
    import pi.core.AppError;
    import pi.core.DateUtil;

    /** Creates the schema from the generated statement list (see tools/gen_schema_as.js and sql/schema.sql). */
    public class Schema {
        public static const VERSION:String = "1";

        public static function exists(db:Database):Boolean {
            return db.scalar("SELECT COUNT(*) FROM sqlite_master WHERE type='table' AND name='app_config'") > 0;
        }

        /** Creates every table and index in one transaction. Refuses a database that already has the schema. */
        public static function create(db:Database):void {
            if (exists(db)) {
                throw AppError.state("The database already has a schema. Delete the demo database file to start over.");
            }
            db.tx(function():void {
                var stmts:Array = SchemaSql.STATEMENTS;
                for (var i:int = 0; i < stmts.length; i++) {
                    db.exec(String(stmts[i]));
                }
                db.exec("INSERT INTO app_config (key, value, updated_at) VALUES ('schema_version', :v, :t)",
                    {v: VERSION, t: DateUtil.stamp()});
            });
        }

        public static function version(db:Database):String {
            if (!exists(db)) {
                return null;
            }
            var v:* = db.scalar("SELECT value FROM app_config WHERE key='schema_version'");
            return v == null ? null : String(v);
        }

        /** Names of all user tables (for reset, backup and tests). */
        public static function tables(db:Database):Array {
            var rows:Array = db.query("SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%' ORDER BY name");
            var out:Array = [];
            for (var i:int = 0; i < rows.length; i++) {
                out.push(String(rows[i].name));
            }
            return out;
        }
    }
}
