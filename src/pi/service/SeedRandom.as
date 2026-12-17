package pi.service {
    import pi.core.AppError;

    /**
     * Deterministic pseudo-random numbers for the demo generator (Park-Miller "minimal standard" LCG). The same seed
     * always gives the same sequence, so a reload produces the same demo records. Every intermediate product stays
     * below 2^53, so Number arithmetic is exact.
     */
    public class SeedRandom {
        private static const MULTIPLIER:Number = 16807;
        private static const MODULUS:Number = 2147483647;
        private var _state:Number;

        public function SeedRandom(seed:int) {
            var s:Number = Math.abs(seed) % MODULUS;
            // a zero state would stay zero forever, so it is moved to 1
            _state = (s == 0) ? 1 : s;
        }

        /** A value strictly between 0 and 1. */
        public function next():Number {
            _state = (_state * MULTIPLIER) % MODULUS;
            return _state / MODULUS;
        }

        /** A whole number from 0 up to n - 1. */
        public function nextInt(n:int):int {
            if (n < 1) {
                throw AppError.validation("The random range must be at least 1.");
            }
            return int(next() * n);
        }

        /** A whole number from lo to hi, both included. */
        public function range(lo:int, hi:int):int {
            if (hi < lo) {
                throw AppError.validation("The random range is reversed.");
            }
            return lo + nextInt(hi - lo + 1);
        }

        public function pick(items:Array):* {
            if (items == null || items.length == 0) {
                throw AppError.validation("Nothing to pick from.");
            }
            return items[nextInt(items.length)];
        }

        /** True with the given percentage chance (0 to 100). */
        public function chance(percent:int):Boolean {
            return nextInt(100) < percent;
        }
    }
}
