package pi.core {
    import pi.db.Database;

    /**
     * Audit trail. Rows record who, which entity, what, the outcome and when. Never put passwords, hashes, salts or full
     * document contents in `detail`. Audit rows written inside Database.tx() roll back with it (by design for failures
     * of the same transaction); use Audit.denied() / logNow() outside a transaction for events that must survive.
     */
    public class Audit {
        public static const OK:String = "OK";
        public static const DENIED:String = "DENIED";
        public static const FAILED:String = "FAILED";

        public static function record(db:Database, userId:Number, username:String, entity:String, entityId:*, action:String, outcome:String = "OK", detail:String = null):void {
            var d:String = detail;
            if (d != null && d.length > 500) {
                d = d.substr(0, 500);
            }
            db.exec("INSERT INTO audit_log (ts, user_id, username, entity, entity_id, action, outcome, detail) " +
                "VALUES (:ts, :uid, :un, :entity, :eid, :action, :outcome, :detail)",
                {ts: DateUtil.stamp(), uid: userId, un: username, entity: entity,
                    eid: entityId == null ? null : String(entityId), action: action, outcome: outcome, detail: d});
        }

        /** Audit search. Every filter is optional (pass null or ""); results newest first, bounded by limit. */
        public static function search(db:Database, entity:String, username:String, action:String, outcome:String,
                                      fromDate:String, toDate:String, limit:int):Array {
            var where:Array = [];
            var p:Object = {};
            if (entity != null && entity != "") {
                where.push("entity = :entity");
                p.entity = entity;
            }
            if (username != null && username != "") {
                where.push("username = :un");
                p.un = username;
            }
            if (action != null && action != "") {
                where.push("action LIKE :action ESCAPE '\\'");
                p.action = "%" + Database.likeEscape(action) + "%";
            }
            if (outcome != null && outcome != "") {
                where.push("outcome = :outcome");
                p.outcome = outcome;
            }
            if (fromDate != null && fromDate != "") {
                where.push("ts >= :from");
                p.from = fromDate + " 00:00:00";
            }
            if (toDate != null && toDate != "") {
                where.push("ts <= :to");
                p.to = toDate + " 23:59:59";
            }
            var lim:int = Config.boundedLimit(db, limit);
            var sql:String = "SELECT * FROM audit_log" + (where.length > 0 ? " WHERE " + where.join(" AND ") : "") +
                " ORDER BY id DESC LIMIT " + lim;
            return db.query(sql, p);
        }
    }
}
