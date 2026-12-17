package pi.service {

    /**
     * Invented names, streets and places for the demo data. None of them belongs to a real person, business or
     * address. Each place keeps only the first three digits of its ZIP; SeedService adds two random digits.
     */
    public class SeedData {
        public static const FIRST_NAMES:Array = ["Alex", "Maria", "Samuel", "Priya", "Daniel", "Grace",
            "Omar", "Hannah", "Lucas", "Mei", "Noah", "Ruth"];

        public static const LAST_NAMES:Array = ["Carver", "Delgado", "Whitfield", "Okafor", "Brandt", "Kowalski",
            "Mercer", "Novak", "Ferreira", "Ishida", "Lindqvist", "Quinn"];

        public static const ORG_NAMES:Array = ["Harbor Bakery", "Summit Dental", "Oakline Hardware", "Redwood Print",
            "Blue Pine Clinic", "Keystone Auto Body", "Lantern Florist", "Ridge Fitness"];

        public static const STREETS:Array = ["Maple Ave", "Cedar Ln", "Elm St", "Birch Rd", "Willow Ct",
            "Hickory Dr", "Juniper Way", "Aspen Blvd", "Spruce Pl", "Alder St"];

        public static const PLACES:Array = [
            {city: "Columbus", state: "OH", zip3: "432"},
            {city: "Austin", state: "TX", zip3: "733"},
            {city: "Denver", state: "CO", zip3: "802"},
            {city: "Phoenix", state: "AZ", zip3: "850"},
            {city: "Atlanta", state: "GA", zip3: "303"},
            {city: "Tampa", state: "FL", zip3: "336"},
            {city: "Raleigh", state: "NC", zip3: "276"},
            {city: "Omaha", state: "NE", zip3: "681"},
            {city: "Boise", state: "ID", zip3: "837"},
            {city: "Madison", state: "WI", zip3: "537"}
        ];
    }
}
