package pi.db {
    import flash.data.SQLConnection;
    import flash.data.SQLMode;
    import flash.data.SQLResult;
    import flash.data.SQLStatement;
    import flash.errors.SQLError;
    import flash.filesystem.File;

    import pi.core.AppError;

    /**
     * Thin synchronous wrapper over flash.data.SQLConnection (AIR's built-in SQLite).
     * All SQL uses named parameters (":name"); values are never concatenated into SQL.
     * Sync mode blocks the UI thread while a statement runs; this is acceptable for small local data and is
     * recorded as a limitation in docs/ARCHITECTURE.md.
     *
     * Transactions: tx(fn) runs fn inside BEGIN/COMMIT and rolls back on any thrown Error. Nested tx() calls join the
     * outer one. An inner failure MUST propagate (rethrow) or the outer transaction will commit a partial result.
     */
    public class Database {
        private var _conn:SQLConnection;
        private var _depth:int = 0;
        private var _path:String = "";
        /** Technical detail of the last database error. For logs only; never shown to users. */
        public var lastDetail:String = "";
        /** Test hook: the next statement whose SQL contains this text throws AppError(DB), then the hook clears. */
        public var failOnSql:String = null;

        public function Database() {
            _conn = new SQLConnection();
        }

        public function get isOpen():Boolean {
            return _conn.connected;
        }

        public function get path():String {
            return _path;
        }

        public function get inTransaction():Boolean {
            return _depth > 0;
        }

        /** Opens (creating if absent) the database file. The file is always a local file path; there is no server. */
        public function open(file:File):void {
            try {
                _conn.open(file, SQLMode.CREATE);
                _path = file.nativePath;
            } catch (e:Error) {
                lastDetail = e.message;
                throw new AppError("The local database could not be opened. Check the file and folder permissions.", AppError.DB);
            }
        }

        /** In-memory database for automated tests only. Data vanishes on close(); it is never a substitute for the file database. */
        public function openMemory():void {
            try {
                _conn.open(null, SQLMode.CREATE);
                _path = ":memory:";
            } catch (e:Error) {
                lastDetail = e.message;
                throw new AppError("The in-memory test database could not be opened.", AppError.DB);
            }
        }

        public function close():void {
            if (_conn.connected) {
                if (_depth > 0) {
                    try {
                        _conn.rollback();
                    } catch (e:Error) {
                    }
                    _depth = 0;
                }
                _conn.close();
            }
        }

        private function prepare(sql:String, params:Object):SQLStatement {
            if (!_conn.connected) {
                throw new AppError("The database is not open.", AppError.DB);
            }
            if (failOnSql != null && sql.indexOf(failOnSql) >= 0) {
                failOnSql = null;
                throw new AppError("The database rejected the operation (injected test failure).", AppError.DB);
            }
            var st:SQLStatement = new SQLStatement();
            st.sqlConnection = _conn;
            st.text = sql;
            if (params != null) {
                for (var key:String in params) {
                    var v:* = params[key];
                    if (v is Number && (isNaN(v) || !isFinite(v))) {
                        throw new AppError("A numeric value was not valid.", AppError.VALIDATION);
                    }
                    st.parameters[":" + key] = (v === undefined) ? null : v;
                }
            }
            return st;
        }

        private function run(sql:String, params:Object):SQLResult {
            var st:SQLStatement = prepare(sql, params);
            try {
                st.execute();
            } catch (e:SQLError) {
                lastDetail = e.details + " (operation " + e.operation + ")";
                throw new AppError("The database rejected the operation. A data rule was not met.", AppError.DB);
            }
            return st.getResult();
        }

        /** Runs a SELECT and returns an Array of row Objects keyed by column name; empty Array when no rows. */
        public function query(sql:String, params:Object = null):Array {
            var r:SQLResult = run(sql, params);
            return (r == null || r.data == null) ? [] : r.data;
        }

        /** First row or null. */
        public function one(sql:String, params:Object = null):Object {
            var rows:Array = query(sql, params);
            return rows.length > 0 ? rows[0] : null;
        }

        /** First column of the first row, or null. The SELECT should name one column. */
        public function scalar(sql:String, params:Object = null):* {
            var row:Object = one(sql, params);
            if (row == null) {
                return null;
            }
            for (var k:String in row) {
                return row[k];
            }
            return null;
        }

        /** INSERT; returns the new row id. */
        public function insert(sql:String, params:Object = null):Number {
            var r:SQLResult = run(sql, params);
            return r.lastInsertRowID;
        }

        /** UPDATE / DELETE / DDL; returns the number of rows changed. */
        public function exec(sql:String, params:Object = null):int {
            var r:SQLResult = run(sql, params);
            return r == null ? 0 : r.rowsAffected;
        }

        public function tx(fn:Function):* {
            if (_depth > 0) {
                return fn();
            }
            if (!_conn.connected) {
                throw new AppError("The database is not open.", AppError.DB);
            }
            _conn.begin();
            _depth = 1;
            var result:*;
            try {
                result = fn();
                _conn.commit();
                _depth = 0;
            } catch (e:Error) {
                try {
                    _conn.rollback();
                } catch (r:Error) {
                    lastDetail = "rollback failed: " + r.message;
                }
                _depth = 0;
                throw e;
            }
            return result;
        }

        /** Escapes % _ and \ so user text can be used in LIKE ... ESCAPE '\'. Caller wraps with % as needed. */
        public static function likeEscape(term:String):String {
            return term.split("\\").join("\\\\").split("%").join("\\%").split("_").join("\\_");
        }
    }
}
