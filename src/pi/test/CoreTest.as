package pi.test {
    import pi.core.AppError;
    import pi.core.Clock;
    import pi.core.Csv;
    import pi.core.DateUtil;
    import pi.core.Money;
    import pi.core.Ref;
    import pi.core.Validate;
    import pi.db.Database;
    import pi.db.Schema;

    /**
     * Money, dates, validation, CSV, reference numbers, transactions and schema creation. Expected values are worked by
     * hand in the comments. Clock is 2012-03-15 12:00:00 (TestSupport.newDb). Status: Not run.
     */
    public class CoreTest extends TestCase {
        private var db:Database;

        override public function setUp():void {
            db = TestSupport.newDb();
        }

        override public function tearDown():void {
            db.close();
        }

        override public function register():void {
            // Money: integer cents; round-half-up happens once, in the multiply or divide step.
            add("Money.round is half-up", function():void {
                assertEquals(3, Money.round(2.5), "2.5 -> 3");
                assertEquals(2, Money.round(2.4999), "2.4999 -> 2");
                assertEquals(1, Money.round(0.5), "0.5 -> 1");
            });

            add("mulPermille: 1001 x 1.500 = 1501.5 -> 1502; 1 x 0.499 = 0.499 -> 0", function():void {
                // floor((cents * permille + 500) / 1000)
                assertEquals(1502, Money.mulPermille(1001, 1500));
                assertEquals(999, Money.mulPermille(999, 1000), "factor 1.000");
                assertEquals(1, Money.mulPermille(1, 500), "0.5 -> 1");
                assertEquals(0, Money.mulPermille(1, 499), "0.499 -> 0");
            });

            add("mulBp: 12345 x 12% = 1481.4 -> 1481; 10001 x 50% = 5000.5 -> 5001", function():void {
                // floor((cents * bp + 5000) / 10000)
                assertEquals(1481, Money.mulBp(12345, 1200));
                assertEquals(5001, Money.mulBp(10001, 5000));
                assertEquals(1200, Money.mulBp(10000, 1200), "10000 cents at 12% is exactly 1200");
            });

            add("split: 1000001 into 3 is 333333, 333333, 333335 (last part absorbs the remainder)", function():void {
                // base 333333; 1000001 - 2 x 333333 = 333335
                assertEquals("333333,333333,333335", Money.split(1000001, 3).join(","));
                // base 2; last part 10 - 6 = 4
                assertEquals("2,2,2,4", Money.split(10, 4).join(","));
                assertEquals("0,0,0", Money.split(0, 3).join(","));
                assertEquals("100", Money.split(100, 1).join(","));
            });

            add("split refuses fewer than one part", function():void {
                assertThrows(function():void { Money.split(10, 0); }, AppError.VALIDATION);
            });

            add("parse accepts grouping, a dollar sign, one or two decimals and surrounding spaces", function():void {
                assertEquals(123450, Money.parse("1,234.5"));
                assertEquals(1200, Money.parse("$12"));
                assertEquals(1234, Money.parse("12.34"));
                assertEquals(-50, Money.parse("-0.5"));
                assertEquals(700, Money.parse(" 7 "));
            });

            add("parse returns NaN for malformed amounts", function():void {
                assertTrue(isNaN(Money.parse("1.234")), "three decimals");
                assertTrue(isNaN(Money.parse("1e3")), "exponent");
                assertTrue(isNaN(Money.parse("abc")));
                assertTrue(isNaN(Money.parse("")));
                assertTrue(isNaN(Money.parse(null)));
            });

            add("fmt groups thousands and always shows two decimals", function():void {
                assertEquals("1,234.56", Money.fmt(123456));
                assertEquals("1,000,000.00", Money.fmt(100000000));
                assertEquals("0.05", Money.fmt(5));
                assertEquals("-1,234.56", Money.fmt(-123456));
                assertEquals("1234.56", Money.plain(123456));
            });

            add("isCents accepts whole numbers only", function():void {
                assertTrue(Money.isCents(100));
                assertFalse(Money.isCents(1.5));
                assertFalse(Money.isCents(NaN));
            });

            // Dates: calendar arithmetic is done in UTC on ISO text.
            add("addMonths clamps to the end of a shorter month", function():void {
                assertEquals("2012-02-29", DateUtil.addMonths("2012-01-31", 1), "leap February");
                assertEquals("2011-02-28", DateUtil.addMonths("2011-01-31", 1), "common February");
                assertEquals("2012-02-29", DateUtil.addMonths("2012-03-31", -1));
                assertEquals("2013-01-31", DateUtil.addMonths("2012-01-31", 12));
                assertEquals("2013-01-15", DateUtil.addMonths("2012-12-15", 1), "year rollover");
            });

            add("leap years and day arithmetic across February", function():void {
                assertTrue(DateUtil.isLeap(2012));
                assertTrue(DateUtil.isLeap(2000), "divisible by 400");
                assertFalse(DateUtil.isLeap(1900), "divisible by 100 but not 400");
                assertFalse(DateUtil.isLeap(2011));
                assertEquals("2012-02-29", DateUtil.addDays("2012-02-28", 1));
                assertEquals("2013-01-01", DateUtil.addDays("2012-12-31", 1));
                assertEquals(2, DateUtil.daysBetween("2012-02-28", "2012-03-01"), "2012 has Feb 29");
                assertEquals(1, DateUtil.daysBetween("2011-02-28", "2011-03-01"), "2011 does not");
                assertEquals(-14, DateUtil.daysBetween("2012-03-15", "2012-03-01"), "b earlier than a");
            });

            add("parse rejects malformed and impossible dates", function():void {
                assertNull(DateUtil.parse("2011-02-29"), "not a leap year");
                assertNull(DateUtil.parse("2012-13-01"), "month 13");
                assertNull(DateUtil.parse("2012-1-01"), "not zero padded");
                assertNull(DateUtil.parse("2012/01/01"));
                assertNull(DateUtil.parse(null));
                assertNotNull(DateUtil.parse("2012-02-29"));
                assertFalse(DateUtil.isValid("2012-04-31"), "April has 30 days");
            });

            add("parseStamp rejects a bad time; addMinutes and minutesBetween work across midnight", function():void {
                assertNull(DateUtil.parseStamp("2012-03-15 25:00:00"));
                assertNotNull(DateUtil.parseStamp("2012-03-15 12:30:00"));
                // 23:50 + 15 minutes
                assertEquals("2012-03-16 00:05:00", DateUtil.addMinutes("2012-03-15 23:50:00", 15));
                // 12:00:00 to 12:20:30 is 20 min 30 s
                assertEquals(20.5, DateUtil.minutesBetween("2012-03-15 12:00:00", "2012-03-15 12:20:30"));
            });

            add("today and stamp follow the fixed clock", function():void {
                Clock.setFixedIso("2012-03-15", "23:59:59");
                assertEquals("2012-03-15", DateUtil.today());
                assertEquals("2012-03-15 23:59:59", DateUtil.stamp());
            });

            // Validate: each rule throws VALIDATION with a user-safe message.
            add("email accepts ordinary addresses and rejects malformed ones", function():void {
                assertTrue(Validate.isEmail("a.b+c@example.com"));
                assertTrue(Validate.isEmail("x@mail.example.zz"));
                assertFalse(Validate.isEmail("no-at-sign.example.com"));
                assertFalse(Validate.isEmail("a@b.c"), "one-letter top-level domain");
                assertFalse(Validate.isEmail("a b@example.com"), "space");
                assertThrows(function():void { Validate.email("bad", "Email"); }, AppError.VALIDATION);
            });

            add("state trims and upper-cases; zip takes 5 digits or ZIP+4", function():void {
                assertEquals("CA", Validate.state(" ca "));
                assertThrows(function():void { Validate.state("XX"); }, AppError.VALIDATION);
                assertEquals("02139", Validate.zip("02139"));
                assertEquals("02139-4307", Validate.zip("02139-4307"));
                assertThrows(function():void { Validate.zip("2139"); }, AppError.VALIDATION);
                assertThrows(function():void { Validate.zip("02139-43"); }, AppError.VALIDATION);
            });

            add("intRange accepts both bounds and rejects fractions, text and out-of-range values", function():void {
                assertEquals(5, Validate.intRange("5", 1, 10, "Count"));
                assertEquals(10, Validate.intRange(10, 1, 10, "Count"));
                assertThrows(function():void { Validate.intRange(11, 1, 10, "Count"); }, AppError.VALIDATION);
                assertThrows(function():void { Validate.intRange(5.5, 1, 10, "Count"); }, AppError.VALIDATION);
                assertThrows(function():void { Validate.intRange("abc", 1, 10, "Count"); }, AppError.VALIDATION);
            });

            add("positiveCents needs a whole, positive number of cents", function():void {
                assertEquals(1, Validate.positiveCents(1, "Amount"));
                assertThrows(function():void { Validate.positiveCents(0, "Amount"); }, AppError.VALIDATION);
                assertThrows(function():void { Validate.positiveCents(-5, "Amount"); }, AppError.VALIDATION);
                assertThrows(function():void { Validate.positiveCents(0.5, "Amount"); }, AppError.VALIDATION);
            });

            // Csv: quotes are doubled; text starting with = + - @ tab or CR gets an apostrophe; Numbers are written as is.
            add("Csv.field quotes values with commas, quotes or newlines", function():void {
                assertEquals("plain", Csv.field("plain"));
                assertEquals("\"a,b\"", Csv.field("a,b"));
                assertEquals("\"say \"\"hi\"\"\"", Csv.field("say \"hi\""));
                assertEquals("\"line1\nline2\"", Csv.field("line1\nline2"));
                assertEquals("", Csv.field(null));
            });

            add("Csv.field prefixes formula-like text with an apostrophe; Numbers are not altered", function():void {
                assertEquals("'=SUM(A1)", Csv.field("=SUM(A1)"));
                assertEquals("'+1", Csv.field("+1"));
                assertEquals("'-5.00", Csv.field("-5.00"));
                assertEquals("'@cmd", Csv.field("@cmd"));
                assertEquals("it's", Csv.field("it's"), "an apostrophe inside text is not a prefix");
                assertEquals("-5", Csv.field(Number(-5)));
                assertEquals("12.5", Csv.field(12.5));
            });

            add("Csv.row and Csv.table join with commas and CRLF", function():void {
                assertEquals("a,1,'=x", Csv.row(["a", Number(1), "=x"]));
                assertEquals("h1,h2\r\nx,\"y,z\"\r\n", Csv.table(["h1", "h2"], [["x", "y,z"]]));
            });

            // Ref: one counter per prefix, zero padded to six digits, rolled back with the transaction that drew it.
            add("Ref.next numbers sequentially per prefix", function():void {
                assertEquals("CUS-000001", Ref.next(db, Ref.CUSTOMER));
                assertEquals("CUS-000002", Ref.next(db, Ref.CUSTOMER));
                assertEquals("POL-000001", Ref.next(db, Ref.POLICY), "each prefix has its own counter");
                assertEquals("CUS-000003", Ref.next(db, Ref.CUSTOMER));
            });

            add("Ref.format pads to six digits and never truncates", function():void {
                assertEquals("CLM-000007", Ref.format(Ref.CLAIM, 7));
                assertEquals("INV-1234567", Ref.format(Ref.INVOICE, 1234567));
            });

            add("a rolled-back transaction gives its reference number back", function():void {
                assertThrows(function():void {
                    db.tx(function():void {
                        Ref.next(db, Ref.CUSTOMER);
                        throw AppError.validation("stop");
                    });
                }, AppError.VALIDATION);
                assertEquals("CUS-000001", Ref.next(db, Ref.CUSTOMER));
            });

            // Database.tx: commit, rollback on throw, nested calls join the outer transaction, failOnSql leaves no partial rows.
            add("tx commits when the block returns", function():void {
                db.tx(function():void {
                    db.exec("INSERT INTO counter (name, value) VALUES ('tx_ok', 1)");
                });
                assertEquals(1, TestSupport.count(db, "counter"));
                assertEquals(1, int(db.scalar("SELECT COUNT(*) FROM counter WHERE name = 'tx_ok'")));
                assertFalse(db.inTransaction);
            });

            add("tx rolls back and rethrows when the block throws", function():void {
                assertThrows(function():void {
                    db.tx(function():void {
                        db.exec("INSERT INTO counter (name, value) VALUES ('tx_bad', 1)");
                        throw AppError.validation("stop");
                    });
                }, AppError.VALIDATION);
                assertEquals(0, TestSupport.count(db, "counter"));
                assertFalse(db.inTransaction);
            });

            add("a failing nested tx propagates and the outer tx rolls back everything", function():void {
                var before:int = TestSupport.count(db, "counter");
                assertThrows(function():void {
                    db.tx(function():void {
                        db.exec("INSERT INTO counter (name, value) VALUES ('outer', 1)");
                        db.tx(function():void {
                            db.exec("INSERT INTO counter (name, value) VALUES ('inner', 1)");
                            throw AppError.validation("inner failed");
                        });
                    });
                }, AppError.VALIDATION);
                assertEquals(before, TestSupport.count(db, "counter"));
                assertFalse(db.inTransaction);
            });

            add("failOnSql inside a tx leaves no partial rows and the hook fires once", function():void {
                var before:int = TestSupport.count(db, "counter");
                db.failOnSql = "VALUES (:n, 2)";
                assertThrows(function():void {
                    db.tx(function():void {
                        db.exec("INSERT INTO counter (name, value) VALUES (:n, 1)", {n: "part_one"});
                        db.exec("INSERT INTO counter (name, value) VALUES (:n, 2)", {n: "part_two"});
                    });
                }, AppError.DB);
                assertEquals(before, TestSupport.count(db, "counter"), "the first insert was rolled back");
                assertNull(db.failOnSql, "the hook clears itself");
            });

            add("Schema.create refuses a second run and leaves the version row alone", function():void {
                assertEquals(Schema.VERSION, Schema.version(db));
                assertThrows(function():void { Schema.create(db); }, AppError.STATE);
                assertEquals(1, int(db.scalar("SELECT COUNT(*) FROM app_config WHERE key = 'schema_version'")));
            });
        }
    }
}
