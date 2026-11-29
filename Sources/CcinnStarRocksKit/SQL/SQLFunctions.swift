import Foundation

/// A built-in function offered by completion.
public struct SQLFunction: Sendable, Hashable {
    public enum Category: String, Sendable, CaseIterable {
        case aggregate, window, date, string, math, conditional, json, variant, array, map, bitmap, hll, tableFunction, system
    }

    public let name: String
    public let signature: String
    public let summary: String
    public let category: Category

    /// Called without arguments (`now()`): nothing is typed between its parentheses.
    public var takesNoArguments: Bool { signature.hasPrefix(name + "()") }
}

/// The functions completion offers: the commonly used ones of those StarRocks lists (`SHOW BUILTIN FUNCTIONS`), checked
/// against 4.1. State combinators (`sum_merge`, …) and engine internals are left out.
public enum SQLFunctions {
    public static let all: [SQLFunction] = tables.flatMap { (table: (category: SQLFunction.Category, rows: String)) -> [SQLFunction] in
        functions(table.rows, table.category)
    }

    public static let names: Set<String> = Set(all.map { $0.name.uppercased() })

    /// `signature | summary` per line; the name is what stands before the parenthesis.
    private static func functions(_ rows: String, _ category: SQLFunction.Category) -> [SQLFunction] {
        rows.split(separator: "\n").compactMap { (row: Substring) -> SQLFunction? in
            let parts = row.components(separatedBy: " | ")
            guard parts.count == 2, let name = parts[0].split(separator: "(").first else { return nil }
            return SQLFunction(name: String(name), signature: parts[0], summary: parts[1], category: category)
        }
    }

    private static let tables: [(category: SQLFunction.Category, rows: String)] = [
        (.aggregate, aggregateFunctions),
        (.bitmap, bitmapFunctions),
        (.hll, hllFunctions),
        (.window, windowFunctions),
        (.date, dateFunctions),
        (.string, stringFunctions),
        (.json, jsonFunctions),
        (.variant, variantFunctions),
        (.math, mathFunctions),
        (.conditional, conditionalFunctions),
        (.array, arrayFunctions),
        (.map, mapFunctions),
        (.tableFunction, tableFunctionFunctions),
        (.system, systemFunctions),
    ]

    private static let aggregateFunctions = """
        count(expr) | Number of non-NULL values
        sum(expr) | Sum of values
        avg(expr) | Average of values
        min(expr) | Minimum value
        max(expr) | Maximum value
        any_value(expr) | An arbitrary value from the group
        approx_count_distinct(expr) | Approximate distinct count (HLL)
        ndv(expr) | Approximate distinct count
        count_if(condition) | Rows where the condition is true
        group_concat(expr [ORDER BY …] [SEPARATOR sep]) | Concatenate values of a group
        array_agg(expr [ORDER BY …]) | Collect values into an array
        percentile_approx(expr, p) | Approximate percentile (0–1)
        percentile_cont(expr, p) | Exact continuous percentile
        max_by(value, order) | Value at the maximum of order
        min_by(value, order) | Value at the minimum of order
        stddev(expr) | Population standard deviation
        variance(expr) | Population variance
        approx_top_k(expr [, k]) | Most frequent values, approximately
        array_agg_distinct(expr) | Collect distinct values into an array
        array_unique_agg(array) | Distinct elements of a group's arrays
        bool_or(condition) | Whether the condition is true for any row
        corr(x, y) | Pearson correlation
        covar_pop(x, y) | Population covariance
        covar_samp(x, y) | Sample covariance
        ds_hll_count_distinct(expr [, lgk, type]) | Approximate distinct count (DataSketches HLL)
        ds_theta_count_distinct(expr) | Approximate distinct count (DataSketches Theta)
        grouping(column) | 1 where ROLLUP, CUBE or GROUPING SETS left the column out
        grouping_id(a, b, …) | Bit vector of grouping()
        histogram(expr, buckets, sample_ratio [, mcv]) | Histogram of a column as JSON
        map_agg(key, value) | Collect pairs into a map
        multi_distinct_count(expr) | Distinct count, computed in one pass
        multi_distinct_sum(expr) | Sum of distinct values
        percentile_approx_weighted(expr, weight, p) | Approximate weighted percentile
        percentile_disc(expr, p) | Exact percentile: a value of the group
        percentile_union(percentile) | Merge PERCENTILE values
        retention(array_of_conditions) | Retention steps reached, as an array of 0/1
        stddev_samp(expr) | Sample standard deviation
        sum_map(map) | Sum of map values by key
        variance_samp(expr) | Sample variance
        window_funnel(window, time, mode, array_of_conditions) | Deepest funnel step reached within the window
        """

    private static let bitmapFunctions = """
        bitmap_union_count(bitmap) | Distinct count of a bitmap column
        bitmap_union(bitmap) | Union of bitmaps
        bitmap_count(bitmap) | Cardinality of a bitmap
        to_bitmap(int) | Bitmap with one value
        bitmap_contains(bitmap, value) | Whether the bitmap contains value
        bitmap_agg(int) | Bitmap of a group's integers
        bitmap_and(a, b, …) | Intersection of bitmaps
        bitmap_andnot(a, b) | Values of a that are not in b
        bitmap_empty() | Empty bitmap
        bitmap_from_string('1,2,3') | Bitmap from comma-separated integers
        bitmap_has_any(a, b) | Whether two bitmaps share a value
        bitmap_hash(expr) | Bitmap with the 32-bit hash of a value
        bitmap_hash64(expr) | Bitmap with the 64-bit hash of a value
        bitmap_intersect(bitmap) | Intersection of a group's bitmaps
        bitmap_max(bitmap) | Largest value
        bitmap_min(bitmap) | Smallest value
        bitmap_or(a, b, …) | Union of bitmaps
        bitmap_remove(bitmap, value) | Bitmap without one value
        bitmap_subset_in_range(bitmap, start, end) | Values in [start, end)
        bitmap_subset_limit(bitmap, start, limit) | Up to limit values from start
        bitmap_to_array(bitmap) | Values as an array
        bitmap_to_string(bitmap) | Values as comma-separated text
        bitmap_union_int(int) | Distinct count of an integer column
        bitmap_xor(a, b, …) | Values in exactly one bitmap
        intersect_count(bitmap, column, value, …) | Distinct count of the intersection by filter values
        sub_bitmap(bitmap, offset, count) | Part of a bitmap by position
        """

    private static let hllFunctions = """
        hll_union_agg(hll) | Distinct count of an HLL column
        hll_hash(expr) | HLL with one value
        hll_cardinality(hll) | Distinct count of an HLL value
        hll_empty() | Empty HLL
        hll_raw_agg(hll) | Union of a group's HLLs
        hll_union(hll) | Union of a group's HLLs
        percentile_hash(double) | PERCENTILE with one value
        percentile_empty() | Empty PERCENTILE
        percentile_approx_raw(percentile, p) | Percentile of a PERCENTILE value
        """

    private static let windowFunctions = """
        row_number() OVER (…) | Sequential row number
        rank() OVER (…) | Rank with gaps
        dense_rank() OVER (…) | Rank without gaps
        ntile(n) OVER (…) | Bucket number
        lag(expr [, offset, default]) OVER (…) | Value from a previous row
        lead(expr [, offset, default]) OVER (…) | Value from a following row
        first_value(expr) OVER (…) | First value in the window
        last_value(expr) OVER (…) | Last value in the window
        cume_dist() OVER (…) | Cumulative distribution
        percent_rank() OVER (…) | Relative rank
        session_number(expr, gap) OVER (…) | Session index: a new one after a gap
        """

    private static let dateFunctions = """
        now() | Current date and time
        current_date() | Current date
        current_timestamp() | Current date and time
        date_trunc('day', datetime) | Truncate to year/quarter/month/week/day/hour/minute
        time_slice(datetime, INTERVAL n unit) | Start of the fixed-size time bucket
        date_format(datetime, '%Y-%m-%d') | Format a date
        str_to_date(str, format) | Parse a date
        to_date(datetime) | Date part
        date_add(date, INTERVAL n unit) | Add an interval
        date_sub(date, INTERVAL n unit) | Subtract an interval
        datediff(end, start) | Days between two dates
        timestampdiff(unit, start, end) | Difference in a unit
        days_add(date, n) | Add days
        days_sub(date, n) | Subtract days
        year(date) | Year
        month(date) | Month 1–12
        day(date) | Day of month
        hour(datetime) | Hour
        minute(datetime) | Minute
        week(date) | Week of year
        dayofweek(date) | Day of week (1 = Sunday)
        last_day(date) | Last day of the month
        from_unixtime(seconds [, format]) | Unix time to datetime
        unix_timestamp([datetime]) | Datetime to Unix time
        add_months(date, n) | Add months
        adddate(date, INTERVAL n unit) | Add an interval
        convert_tz(datetime, from_tz, to_tz) | Convert between time zones
        curdate() | Current date
        current_time() | Current time
        current_timezone() | Session time zone
        date(datetime) | Date part
        date_diff('unit', a, b) | Difference in a unit, truncated
        date_slice(date, INTERVAL n unit) | Start of the fixed-size date bucket
        dayname(date) | Name of the day
        dayofmonth(date) | Day of month
        dayofweek_iso(date) | Day of week (1 = Monday)
        dayofyear(date) | Day of year
        days_diff(end, start) | Days between, by seconds
        from_days(n) | Date from a day number
        from_unixtime_ms(milliseconds) | Unix milliseconds to datetime
        hour_from_unixtime(seconds) | Hour of a Unix time
        hours_add(datetime, n) | Add hours
        hours_diff(end, start) | Hours between
        hours_sub(datetime, n) | Subtract hours
        jodatime_format(datetime, 'yyyy-MM-dd') | Format a date (Joda pattern)
        makedate(year, dayofyear) | Date from year and day of year
        milliseconds_diff(end, start) | Milliseconds between
        minutes_add(datetime, n) | Add minutes
        minutes_diff(end, start) | Minutes between
        minutes_sub(datetime, n) | Subtract minutes
        monthname(date) | Name of the month
        months_add(date, n) | Add months
        months_diff(end, start) | Months between
        months_sub(date, n) | Subtract months
        next_day(date, 'Monday') | Next given weekday
        previous_day(date, 'Monday') | Previous given weekday
        quarter(date) | Quarter 1–4
        sec_to_time(seconds) | Seconds to TIME
        second(datetime) | Second
        seconds_add(datetime, n) | Add seconds
        seconds_diff(end, start) | Seconds between
        seconds_sub(datetime, n) | Subtract seconds
        str2date(str, format) | Parse a date
        str_to_jodatime(str, pattern) | Parse a date (Joda pattern)
        subdate(date, INTERVAL n unit) | Subtract an interval
        time_format(time, '%H:%i:%s') | Format a TIME
        time_to_sec(time) | TIME to seconds
        timediff(end, start) | Difference as TIME
        timestampadd(unit, n, datetime) | Add a number of units
        to_datetime(unixtime [, scale]) | Unix time to datetime
        to_days(date) | Day number of a date
        to_iso8601(datetime) | ISO 8601 text
        utc_timestamp() | Current UTC date and time
        week_iso(date) | ISO week of year
        weekday(date) | Day of week (0 = Monday)
        weekofyear(date) | Week of year
        weeks_add(date, n) | Add weeks
        weeks_diff(end, start) | Weeks between
        weeks_sub(date, n) | Subtract weeks
        years_add(date, n) | Add years
        years_diff(end, start) | Years between
        years_sub(date, n) | Subtract years
        yearweek(date [, mode]) | Year and week
        """

    private static let stringFunctions = """
        concat(a, b, …) | Concatenate strings
        concat_ws(sep, a, b, …) | Concatenate with a separator
        substring(str, pos [, len]) | Substring (1-based)
        length(str) | Length in bytes
        char_length(str) | Length in characters
        lower(str) | Lower case
        upper(str) | Upper case
        trim(str) | Remove surrounding spaces
        replace(str, from, to) | Replace occurrences
        split(str, sep) | Split into an array
        split_part(str, sep, n) | N-th part of a split
        regexp_extract(str, pattern, group) | Extract a regex group
        regexp_replace(str, pattern, replacement) | Replace by regex
        lpad(str, len, pad) | Left-pad
        rpad(str, len, pad) | Right-pad
        instr(str, substr) | Position of a substring
        starts_with(str, prefix) | Whether str starts with prefix
        md5(str) | MD5 hex digest
        parse_url(url, 'HOST') | Part of a URL
        url_extract_parameter(url, name) | Query parameter of a URL
        aes_decrypt(str, key) | AES decryption
        aes_encrypt(str, key) | AES encryption
        append_trailing_char_if_absent(str, char) | Append a character unless it is already last
        ascii(str) | Code of the first character
        base64_decode_string(str) | Decode base64 to text
        char(code) | Character of a code
        crc32(str) | CRC32 checksum
        ends_with(str, suffix) | Whether str ends with suffix
        field(value, a, b, …) | Position of value in the list
        find_in_set(str, 'a,b,c') | Position in a comma-separated list
        format_bytes(n) | Readable size
        from_base64(str) | Decode base64
        hex(x) | Hexadecimal text
        initcap(str) | First letter of each word upper-cased
        locate(substr, str [, pos]) | Position of a substring
        ltrim(str [, chars]) | Remove leading spaces or characters
        money_format(x) | Two decimals with thousands separators
        murmur_hash3_32(str, …) | MurmurHash3, 32 bits
        ngram_search(str, pattern, n) | N-gram similarity, 0–1
        null_or_empty(str) | Whether NULL or empty
        regexp_count(str, pattern) | Number of regex matches
        regexp_extract_all(str, pattern, group) | All matches of a regex group
        regexp_split(str, pattern [, max]) | Split by regex into an array
        repeat(str, n) | Repeat a string
        reverse(str) | Reversed string or array
        rtrim(str [, chars]) | Remove trailing spaces or characters
        sha2(str, bits) | SHA-2 digest (224, 256, 384 or 512 bits)
        space(n) | String of spaces
        strcmp(a, b) | -1, 0 or 1
        strleft(str, n) | First n characters
        strpos(str, substr [, n]) | Position of the n-th occurrence
        strright(str, n) | Last n characters
        str_to_map(str [, pair_sep, key_sep]) | Parse text into a map
        substr(str, pos [, len]) | Substring (1-based)
        substring_index(str, sep, n) | Part before the n-th separator
        to_base64(str) | Encode as base64
        tokenize(tokenizer, str) | Split text with a full-text tokenizer
        translate(str, from, to) | Replace characters one by one
        unhex(str) | Decode hexadecimal text
        url_decode(str) | Decode URL escapes
        url_encode(str) | Encode as URL escapes
        url_extract_host(url) | Host of a URL
        xx_hash3_64(str, …) | XXH3, 64 bits
        """

    private static let jsonFunctions = """
        parse_json(str) | Parse a JSON string
        json_query(json, '$.path') | JSON value at a path
        get_json_string(json, '$.path') | String at a JSON path
        get_json_int(json, '$.path') | Integer at a JSON path
        json_object(key, value, …) | Build a JSON object
        json_array(value, …) | Build a JSON array
        json_length(json) | Length of a JSON array/object
        get_json_bool(json, '$.path') | Boolean at a JSON path
        get_json_double(json, '$.path') | Number at a JSON path
        get_json_object(json, '$.path') | Text at a JSON path
        json_contains(json, candidate) | Whether a JSON value contains another
        json_exists(json, '$.path') | Whether a JSON path exists
        json_keys(json [, '$.path']) | Keys of a JSON object
        json_pretty(json) | Indented JSON text
        json_remove(json, '$.path', …) | JSON without some paths
        json_set(json, '$.path', value, …) | JSON with some paths set
        json_string(json) | JSON as text
        to_json(value) | JSON of a MAP or STRUCT
        """

    private static let variantFunctions = """
        get_variant_bool(variant, '$.path') | Boolean at a VARIANT path
        get_variant_double(variant, '$.path') | Number at a VARIANT path
        get_variant_int(variant, '$.path') | Integer at a VARIANT path
        get_variant_string(variant, '$.path') | String at a VARIANT path
        variant_query(variant, '$.path') | VARIANT at a path
        """

    private static let mathFunctions = """
        abs(x) | Absolute value
        round(x [, d]) | Round
        floor(x) | Round down
        ceil(x) | Round up
        truncate(x, d) | Truncate decimals
        pow(x, y) | Power
        sqrt(x) | Square root
        ln(x) | Natural logarithm
        log10(x) | Base-10 logarithm
        mod(x, y) | Remainder
        greatest(a, b, …) | Largest argument
        least(a, b, …) | Smallest argument
        rand() | Random number in [0, 1)
        acos(x) | Arc cosine
        asin(x) | Arc sine
        atan(x) | Arc tangent
        atan2(y, x) | Arc tangent of y / x
        bitand(a, b) | Bitwise AND
        bitor(a, b) | Bitwise OR
        bitxor(a, b) | Bitwise XOR
        cbrt(x) | Cube root
        conv(x, from_base, to_base) | Convert between number bases
        cos(x) | Cosine
        cosine_similarity(a, b) | Cosine similarity of two vectors
        approx_cosine_similarity(a, b) | Cosine similarity, answered by a vector index
        degrees(x) | Radians to degrees
        e() | Euler's number
        equiwidth_bucket(value, min, max, buckets) | Bucket of a value in an equi-width histogram
        exp(x) | e to the power x
        fmod(x, y) | Floating-point remainder
        l2_distance(a, b) | Squared Euclidean distance of two vectors
        approx_l2_distance(a, b) | Euclidean distance, answered by a vector index
        log([base,] x) | Logarithm
        log2(x) | Base-2 logarithm
        pi() | π
        pmod(x, y) | Positive remainder
        power(x, y) | Power
        radians(x) | Degrees to radians
        sign(x) | -1, 0 or 1
        sin(x) | Sine
        square(x) | Square
        tan(x) | Tangent
        """

    private static let conditionalFunctions = """
        if(condition, then, else) | Conditional value
        ifnull(expr, fallback) | Fallback for NULL
        nullif(a, b) | NULL when a = b
        coalesce(a, b, …) | First non-NULL argument
        assert_true(condition [, message]) | Fail the query unless true
        isnull(expr) | Whether NULL
        isnotnull(expr) | Whether not NULL
        """

    private static let arrayFunctions = """
        array_length(arr) | Number of elements
        array_contains(arr, value) | Whether arr contains value
        array_join(arr, sep) | Join elements into a string
        array_distinct(arr) | Distinct elements
        array_sort(arr) | Sorted elements
        element_at(arr, index) | Element at a 1-based index
        all_match(x -> condition, arr) | Whether every element matches
        any_match(x -> condition, arr) | Whether any element matches
        array_append(arr, value) | Array with one more element
        array_avg(arr) | Average of elements
        array_concat(a, b, …) | Concatenate arrays
        array_contains_all(arr, part) | Whether arr contains every element of part
        array_cum_sum(arr) | Running sums
        array_difference(arr) | Differences of neighbours
        array_filter(arr, x -> condition) | Elements that match
        array_flatten(arr) | One level flatter
        array_generate(start, end [, step]) | Array of consecutive values
        array_intersect(a, b, …) | Elements in every array
        array_map(x -> expr, arr) | Map each element
        array_max(arr) | Largest element
        array_min(arr) | Smallest element
        array_position(arr, value) | Position of a value (1-based)
        array_remove(arr, value) | Array without a value
        array_repeat(value, n) | A value repeated
        array_slice(arr, offset [, length]) | Part of an array
        array_sortby(x -> key, arr) | Sorted by a key
        array_sum(arr) | Sum of elements
        array_to_bitmap(arr) | Bitmap of an array
        array_top_n(arr, n) | The n largest elements
        arrays_overlap(a, b) | Whether two arrays share an element
        arrays_zip(a, b, …) | Array of structs, element by element
        cardinality(arr) | Number of elements of an array or map
        """

    private static let mapFunctions = """
        distinct_map_keys(map) | Map without duplicate keys
        map_apply((k, v) -> (k, expr), map) | Map each pair
        map_concat(a, b, …) | Merge maps
        map_entries(map) | Array of key/value structs
        map_filter(map, (k, v) -> condition) | Pairs that match
        map_from_arrays(keys, values) | Map from two arrays
        map_keys(map) | Keys as an array
        map_size(map) | Number of pairs
        map_values(map) | Values as an array
        named_struct('name', value, …) | Build a STRUCT
        row(a, b, …) | Build a STRUCT
        """

    private static let tableFunctionFunctions = """
        generate_series(start, end [, step]) | Table of numbers (use with TABLE(…))
        unnest(arr) | Rows from an array
        files('path' = …, 'format' = …) | Read files from object storage
        json_each(json) | Rows of key and value from a JSON object
        subdivide_bitmap(bitmap, size) | Rows of smaller bitmaps
        unnest_bitmap(bitmap) | Rows from a bitmap
        """

    private static let systemFunctions = """
        current_version() | StarRocks version
        current_user() | Authenticated user
        database() | Current database
        catalog() | Current catalog
        uuid() | Random UUID
        sleep(seconds) | Pause (testing)
        connection_id() | Session's connection id
        current_role() | Active roles
        current_warehouse() | Current warehouse
        is_role_in_session(role) | Whether a role is active
        last_query_id() | Id of the session's last query
        typeof(expr) | Type of an expression
        uuid_numeric() | Random UUID as LARGEINT
        uuid_v7() | Time-ordered UUID
        version() | MySQL protocol version
        """
}
