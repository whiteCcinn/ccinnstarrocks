import Foundation

/// What completion knows of the StarRocks dialect beyond `SQLKeywords`: the keywords each position takes, the likeliest
/// first, and the words its grammar turns on. The only syntax file another dialect replaces.
///
/// Checked against the parser of 4.1.7: the integration test "Completion keywords" puts everything offered in a corpus of
/// statements in front of it. Words of other dialects (NATURAL JOIN, ILIKE, XOR, GROUP BY ALL, named windows, WITHIN GROUP,
/// ON DUPLICATE KEY UPDATE, …) are missing on purpose.
enum CompletionKeywords {
    /// `A, B C, D` → the phrases, in order.
    static func list(_ text: String) -> [String] {
        text.split(separator: ",").map { (phrase: Substring) -> String in
            phrase.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }.filter { !$0.isEmpty }
    }

    static func words(_ text: String) -> Set<String> {
        Set(text.split(whereSeparator: \.isWhitespace).map(String.init))
    }

    // MARK: Words the grammar turns on

    /// No keyword is longer; longer words are names without a look.
    static let longestWord = 32

    /// What the parser of 4.1.7 refuses as a name: every word of its vocabulary was tried.
    static let reserved: Set<String> = words("""
    ADD ALL ALTER ANALYZE AND ARRAY AS ASC ASOF BETWEEN BIGINT BITMAP BITSHIFTLEFT BITSHIFTRIGHT BITSHIFTRIGHTLOGICAL \
    BOTH BY CASE CHAR CHARACTER CHECK COLLATE COLUMN COMPACTION CONVERT CREATE CROSS CUBE CURRENT_DATE CURRENT_GROUP \
    CURRENT_ROLE CURRENT_TIME CURRENT_TIMESTAMP CURRENT_USER CURRENT_WAREHOUSE DATABASE DATABASES DECIMAL DECIMAL128 \
    DECIMAL256 DECIMAL32 DECIMAL64 DECIMALV2 DEFAULT DEFERRED DELETE DENSE_RANK DESC DESCRIBE DISTINCT DIV DOUBLE \
    DROP DUAL ELSE EXISTS EXPLAIN FALSE FILES FIRST_VALUE FLOAT FOR FORCE FROM FULL FUNCTION GIN GRANT GROUP GROUPING \
    GROUPING_ID GROUPS HAVING HLL IF IGNORE IMMEDIATE IN INDEX INFILE INNER INSERT INT INTEGER INTERSECT INTO INVOKER \
    IS JOIN JSON KEY KEYS KILL LAG LARGEINT LAST_VALUE LATERAL LEAD LEFT LIKE LIMIT LOAD LOCALTIME LOCALTIMESTAMP \
    MAXVALUE MICROSECOND MILLISECOND MOD NOT NTILE NULL ON OPTIMIZE OR ORDER OUTER OUTFILE OVER PARTITION PERCENTILE \
    PREPARE PRIMARY PROCEDURE RANGE READ REGEXP RELEASE RENAME REPLACE REVOKE RIGHT RLIKE ROWS ROW_NUMBER SCHEMA \
    SCHEMAS SELECT SET SET_VAR SHOW SMALLINT TABLE TERMINATED TEXT THEN TINYINT TO TRUE UNION UNIQUE UNSIGNED UPDATE \
    USE USING VALUES VARCHAR WHEN WHERE WITH
    """)

    /// Names that are back-quoted: reserved words, and words other clauses start with.
    static let quotedNames: Set<String> = reserved.union(SQLKeywords.reserved)

    /// Words that are never an unquoted name of a table or column; every other word may be one (`status`, `date`).
    static let endsName: Set<String> = reserved.union(["EXCEPT", "MINUS"])

    /// Words that are no alias when written without AS: not reserved, but the clause they start is meant.
    static let endsAlias: Set<String> = endsName.union(["ANTI", "AWARE", "PIVOT", "QUALIFY", "SEMI", "TABLET", "TEMPORARY"])

    /// Reserved words that are functions when `(` follows.
    static let callableReserved: Set<String> = words("""
    CHAR CONVERT CURRENT_DATE CURRENT_GROUP CURRENT_ROLE CURRENT_TIME CURRENT_TIMESTAMP CURRENT_USER CURRENT_WAREHOUSE DATABASE \
    DEFAULT DENSE_RANK FIRST_VALUE GROUPING GROUPING_ID IF LAG LAST_VALUE LEAD LEFT LOCALTIME LOCALTIMESTAMP MOD NTILE REPLACE \
    RIGHT ROW_NUMBER SCHEMA
    """)

    /// Reserved words that are whole operands.
    static let literalWords: Set<String> = words("""
    CURRENT_DATE CURRENT_GROUP CURRENT_ROLE CURRENT_TIME CURRENT_TIMESTAMP CURRENT_USER CURRENT_WAREHOUSE DEFAULT FALSE LOCALTIME \
    LOCALTIMESTAMP MAXVALUE NULL TRUE
    """)

    /// Words before an operand that belong to it.
    static let operandPrefixes: Set<String> = words("ALL DISTINCT")

    /// Reserved words between operands.
    static let operatorWords: Set<String> = words("""
    BETWEEN BITSHIFTLEFT BITSHIFTRIGHT BITSHIFTRIGHTLOGICAL COLLATE DIV IN IS LIKE MOD REGEXP RLIKE
    """)

    /// Words that make one literal with the string after them (`DATE '2024-01-01'`).
    static let literalPrefixes: Set<String> = words("DATE DATETIME")

    /// The word of an ODBC escape (`{d '2024-01-01'}`).
    static let escapeWords: Set<String> = words("D FN T TS")

    /// Types with types in angle brackets.
    static let nestedTypes: Set<String> = words("ARRAY MAP STRUCT")

    /// `FROM` inside these calls is part of the call (`EXTRACT(YEAR FROM d)`), not a FROM clause.
    static let callsWithFrom: Set<String> = words("EXTRACT")

    /// `ORDER BY` inside these calls is part of the call.
    static let callsWithOrder: Set<String> = words("ARRAY_AGG ARRAY_AGG_DISTINCT GROUP_CONCAT STRING_AGG")

    /// Calls whose first argument is a unit.
    static let callsWithUnit: Set<String> = words("EXTRACT TIMESTAMPADD TIMESTAMPDIFF")

    static let aggregates: Set<String> = words("""
    ANY_VALUE APPROX_COUNT_DISTINCT APPROX_TOP_K ARRAY_AGG ARRAY_AGG_DISTINCT ARRAY_UNIQUE_AGG AVG BITMAP_AGG BITMAP_INTERSECT \
    BITMAP_UNION BITMAP_UNION_COUNT BITMAP_UNION_INT BOOL_OR CORR COUNT COUNT_IF COVAR_POP COVAR_SAMP DS_HLL_COUNT_DISTINCT \
    DS_THETA_COUNT_DISTINCT GROUP_CONCAT HISTOGRAM HLL_RAW_AGG HLL_UNION HLL_UNION_AGG INTERSECT_COUNT MAP_AGG MAX MAX_BY MIN \
    MIN_BY MULTI_DISTINCT_COUNT MULTI_DISTINCT_SUM NDV PERCENTILE_APPROX PERCENTILE_APPROX_WEIGHTED PERCENTILE_CONT \
    PERCENTILE_DISC PERCENTILE_UNION RETENTION STD STDDEV STDDEV_POP STDDEV_SAMP STRING_AGG SUM SUM_MAP VARIANCE VARIANCE_POP \
    VARIANCE_SAMP VAR_POP VAR_SAMP WINDOW_FUNNEL
    """)

    /// Functions that need OVER.
    static let windowFunctions: Set<String> = words("""
    CUME_DIST DENSE_RANK FIRST_VALUE LAG LAST_VALUE LEAD NTILE PERCENT_RANK RANK ROW_NUMBER SESSION_NUMBER
    """)

    /// What a table function returns, where its name tells.
    static let tableFunctionColumns: [String: [String]] = [
        "UNNEST": ["unnest"], "GENERATE_SERIES": ["generate_series"], "JSON_EACH": ["key", "value"],
        "UNNEST_BITMAP": ["unnest_bitmap"], "SUBDIVIDE_BITMAP": ["subdivide_bitmap"],
    ]

    /// Words that end an unclosed parenthesis: no expression contains them.
    static let queryClauses: Set<String> = words("""
    CROSS EXCEPT FROM FULL GROUP HAVING INNER INTERSECT INTO JOIN LIMIT MINUS ORDER QUALIFY SELECT UNION WHERE
    """)

    /// What follows LEFT or RIGHT when they start a join.
    static let afterJoinSide: Set<String> = words("ANTI JOIN OUTER SEMI")

    /// The clauses of a query, by the word they start with.
    enum Clause: Sendable {
        case from, `where`, groupBy, having, qualify, orderBy, limit, into
    }

    static let clauses: [String: Clause] = [
        "FROM": .from, "WHERE": .where, "GROUP": .groupBy, "HAVING": .having, "QUALIFY": .qualify, "ORDER": .orderBy,
        "LIMIT": .limit, "OFFSET": .limit, "INTO": .into,
    ]

    static let setOperators: Set<String> = words("EXCEPT INTERSECT MINUS UNION")

    /// Reserved words that start a statement, wherever a clause of the statement before them would have to stand.
    static let reservedStatementStarts: Set<String> = words("""
    ALTER CREATE DELETE DESCRIBE DROP EXPLAIN GRANT INSERT KILL REVOKE SELECT SHOW UPDATE
    """)

    static let intervalUnitWords: Set<String> = Set(intervalUnits)

    /// The words a query may start with inside parentheses; VALUES only as a table.
    static let queryWords: Set<String> = words("SELECT VALUES WITH")

    /// What a table can be read at (`FOR VERSION AS OF`).
    static let timeTravels: Set<String> = words("TIMESTAMP VERSION")

    /// The kind of object a phrase of CREATE or DROP names: `OR REPLACE VIEW` → VIEW.
    static func kind(of object: String) -> String {
        let modifiers: Set<String> = ["AGGREGATE", "EXTERNAL", "GLOBAL", "OR", "REPLACE", "TEMPORARY"]
        var words = object.split(separator: " ").map(String.init)[...]
        while let first = words.first, words.count > 1, modifiers.contains(first) { words = words.dropFirst() }
        if let condition = words.firstIndex(of: "IF") { words = words[..<condition] }
        // A function that returns a table.
        if Array(words) == ["TABLE", "FUNCTION"] { return "FUNCTION" }
        return words.joined(separator: " ")
    }

    // MARK: Values of fixed lists

    static let intervalUnits: [String] = list("DAY, HOUR, MINUTE, SECOND, WEEK, MONTH, QUARTER, YEAR, MILLISECOND, MICROSECOND")

    /// Units of EXTRACT.
    static let dateParts: [String] = list("DAY, HOUR, MINUTE, SECOND, WEEK, MONTH, QUARTER, YEAR")
    /// Units of `SUBMIT TASK … EVERY (INTERVAL 1 |`.
    static let taskUnits: [String] = list("DAY, HOUR, MINUTE, SECOND")

    /// Types of columns, parameters and casts.
    static let dataTypes: [String] = list("""
    BIGINT, INT, VARCHAR, STRING, DATE, DATETIME, DECIMAL, DOUBLE, FLOAT, BOOLEAN, TINYINT, SMALLINT, LARGEINT, CHAR, JSON, VARIANT, \
    ARRAY, MAP, STRUCT, BITMAP, HLL, PERCENTILE, VARBINARY, BINARY, TIME, DECIMAL32, DECIMAL64, DECIMAL128, DECIMAL256, INTEGER, \
    NUMERIC, TEXT
    """)

    /// Words a type may start with, beyond those suggested.
    static let typeWords: Set<String> = Set(dataTypes).union(words("DECIMALV2 NUMBER SIGNED UNSIGNED"))

    /// Types of `CAST(… AS |`.
    static let castTypes: [String] = list("""
    BIGINT, INT, VARCHAR, STRING, DATE, DATETIME, DECIMAL, DOUBLE, FLOAT, BOOLEAN, JSON, LARGEINT, TINYINT, SMALLINT, CHAR, ARRAY, MAP, \
    STRUCT, VARIANT, VARBINARY, TIME
    """)

    static let engines: [String] = list("OLAP, HIVE, ICEBERG, HUDI, JDBC, MYSQL, ELASTICSEARCH, FILE")

    static let tableProperties: [String] = list("""
    replication_num, storage_medium, storage_cooldown_time, storage_cooldown_ttl, dynamic_partition.enable, \
    dynamic_partition.time_unit, dynamic_partition.time_zone, dynamic_partition.start, dynamic_partition.end, \
    dynamic_partition.prefix, dynamic_partition.buckets, dynamic_partition.history_partition_num, \
    dynamic_partition.hot_partition_num, dynamic_partition.start_day_of_week, dynamic_partition.start_day_of_month, \
    dynamic_partition.replication_num, partition_live_number, partition_ttl, partition_retention_condition, bloom_filter_columns, \
    bloom_filter_fpp, colocate_with, compression, enable_persistent_index, persistent_index_type, write_quorum, \
    replicated_storage, fast_schema_evolution, unique_constraints, foreign_key_constraints, bucket_size, mutable_bucket_num, \
    storage_type, storage_volume, datacache.enable, datacache.partition_duration, enable_async_write_back, labels.location, \
    binlog_enable, binlog_ttl_second, binlog_max_size, primary_index_cache_expire_sec, base_compaction_forbidden_time_ranges, \
    time_drift_constraint, flat_json.enable, flat_json.null.factor, flat_json.sparsity.factor, flat_json.column.max, file_bundling
    """)

    static let materializedViewProperties: [String] = list("""
    replication_num, storage_medium, storage_cooldown_time, partition_ttl, partition_ttl_number, partition_retention_condition, \
    partition_refresh_number, partition_refresh_strategy, auto_refresh_partitions_limit, excluded_trigger_tables, \
    excluded_refresh_tables, mv_rewrite_staleness_second, enable_query_rewrite, query_rewrite_consistency, \
    force_external_table_query_rewrite, transparent_mv_rewrite_mode, resource_group, session.enable_spill, session.query_timeout, \
    unique_constraints, foreign_key_constraints, colocate_with, bloom_filter_columns, compression, labels.location
    """)

    // MARK: Expressions

    static let queryStarters: [String] = list("SELECT, WITH")
    /// `FROM (|`.
    static let derivedStarters: [String] = list("SELECT, WITH, VALUES")
    static let selectModifiers: [String] = list("DISTINCT, ALL")
    static let selectModifierWords: Set<String> = Set(selectModifiers)

    /// A condition starts.
    static let predicateStarters: [String] = list("""
    NOT, EXISTS, NOT EXISTS, CASE, NULL, TRUE, FALSE, INTERVAL, CURRENT_DATE, CURRENT_TIMESTAMP, CURRENT_TIME, CURRENT_USER
    """)
    /// A value starts.
    static let valueStarters: [String] = list("""
    CASE, NULL, TRUE, FALSE, NOT, EXISTS, INTERVAL, CURRENT_TIMESTAMP, CURRENT_DATE, CURRENT_TIME, CURRENT_USER
    """)
    /// The other side of a comparison starts.
    static let comparandStarters: [String] = list("""
    NULL, TRUE, FALSE, CURRENT_DATE, CURRENT_TIMESTAMP, CURRENT_TIME, CASE, CURRENT_USER
    """)
    static let comparisons: [String] = list("""
    IN, LIKE, IS NULL, IS NOT NULL, BETWEEN, NOT IN, NOT LIKE, NOT BETWEEN, REGEXP, NOT REGEXP, RLIKE, MATCH, MATCH_ANY, MATCH_ALL
    """)
    static let logicalOperators: [String] = list("AND, OR")
    static let otherOperators: [String] = list("DIV, MOD")
    /// An operand starts after an operator, or where only a value can stand.
    static let operandStarters: [String] = list("""
    INTERVAL, CASE, NULL, TRUE, FALSE, CURRENT_TIMESTAMP, CURRENT_DATE, CURRENT_TIME, CURRENT_USER
    """)
    static let afterNot: [String] = list("IN, LIKE, BETWEEN, REGEXP, RLIKE")
    static let afterIs = KeywordPhrases("NULL, NOT NULL")
    static let sortDirections: [String] = list("ASC, DESC, NULLS FIRST, NULLS LAST")
    static let nullOrders: [String] = list("NULLS FIRST, NULLS LAST")

    /// Offered first inside a call.
    static let callOpeners: [String: [String]] = [
        "COUNT": ["DISTINCT"], "SUM": ["DISTINCT"], "AVG": ["DISTINCT"], "MIN": ["DISTINCT"], "MAX": ["DISTINCT"],
        "GROUP_CONCAT": ["DISTINCT"], "ARRAY_AGG": ["DISTINCT"],
    ]
    /// Offered first after an argument.
    static let callFollowers: [String: [String]] = [
        "CAST": ["AS"], "EXTRACT": ["FROM"], "GROUP_CONCAT": ["ORDER BY", "SEPARATOR"], "ARRAY_AGG": ["ORDER BY"],
        "LAG": ["IGNORE NULLS"], "LEAD": ["IGNORE NULLS"], "FIRST_VALUE": ["IGNORE NULLS"], "LAST_VALUE": ["IGNORE NULLS"],
    ]

    static let windowClauses: [String] = list("PARTITION BY, ORDER BY, ROWS BETWEEN, RANGE BETWEEN, ROWS, RANGE")
    static let windowFrames = KeywordPhrases("BETWEEN, UNBOUNDED PRECEDING, UNBOUNDED FOLLOWING, CURRENT ROW, PRECEDING, FOLLOWING, AND")
    static let windowFrameStarts: [String] = list("BETWEEN, UNBOUNDED PRECEDING, CURRENT ROW")
    static let windowFrameBounds: [String] = list("UNBOUNDED PRECEDING, CURRENT ROW, UNBOUNDED FOLLOWING")

    /// What follows an item of a list that is, or starts with, a plain name.
    static let afterListedName: Set<String> = words(", ) = ASC DESC NULLS ;")

    // MARK: Queries

    static let setOperations: [String] = list("UNION ALL, UNION, EXCEPT, INTERSECT, MINUS")
    static let afterSetOperator: [String] = list("ALL, SELECT, DISTINCT")
    static let joins = KeywordPhrases("""
    JOIN, LEFT JOIN, INNER JOIN, RIGHT JOIN, FULL OUTER JOIN, CROSS JOIN, LEFT SEMI JOIN, LEFT ANTI JOIN, RIGHT SEMI JOIN, \
    RIGHT ANTI JOIN, LEFT OUTER JOIN, RIGHT OUTER JOIN, FULL JOIN, NULL AWARE LEFT ANTI JOIN, ASOF JOIN, ASOF LEFT JOIN, \
    ASOF INNER JOIN, ASOF LEFT OUTER JOIN
    """)
    /// Joins suggested whole.
    static let joinPhrases: [String] = list("""
    JOIN, LEFT JOIN, INNER JOIN, RIGHT JOIN, FULL OUTER JOIN, CROSS JOIN, LEFT SEMI JOIN, LEFT ANTI JOIN, ASOF JOIN
    """)
    /// In brackets after a JOIN.
    static let joinHints: [String] = list("BROADCAST, SHUFFLE, BUCKET, COLOCATE")
    /// Which part of a table is read.
    static let tableSelections = KeywordStages("FOR VERSION AS OF, FOR TIMESTAMP AS OF | PARTITION, TEMPORARY PARTITION | TABLET | PIVOT")
    static let groupings = KeywordPhrases("ROLLUP, CUBE, GROUPING SETS")
    static let intoTargets: [String] = list("OUTFILE")
    static let outfileOptions: [String] = list("FORMAT AS, PROPERTIES")
    static let outfileFormats: [String] = list("CSV, PARQUET")

    private static let queryEnd: [String] = setOperations + list("INTO OUTFILE")
    static let afterOutput: [String] = list("FROM, AS, WHERE, GROUP BY, HAVING, ORDER BY, LIMIT") + queryEnd
    static let afterSource: [String] = list("WHERE") + joinPhrases + list("GROUP BY, ORDER BY, LIMIT, HAVING, QUALIFY") + queryEnd
    static let afterWhere: [String] = list("GROUP BY, ORDER BY, LIMIT, HAVING, QUALIFY") + queryEnd
    static let afterGroupBy: [String] = list("HAVING, ORDER BY, LIMIT, QUALIFY") + queryEnd
    static let afterHaving: [String] = list("ORDER BY, LIMIT, QUALIFY") + queryEnd
    static let afterQualify: [String] = list("ORDER BY, LIMIT") + queryEnd
    static let afterOrderBy: [String] = list("LIMIT, INTO OUTFILE")
    static let afterLimit: [String] = list("OFFSET, INTO OUTFILE")
    static let afterOffset: [String] = list("INTO OUTFILE")
    /// After a query that is an operand of a set operation, or the whole of one.
    static let afterQuery: [String] = setOperations + list("ORDER BY, LIMIT")
    static let afterCommonTables: [String] = list("SELECT, UPDATE, DELETE FROM")

    // MARK: Changes

    static let insertPrefixes: [String] = list("INTO, OVERWRITE")
    /// What an INSERT writes, offered wherever it may start.
    static let insertSources: [String] = list("VALUES, SELECT, WITH")
    static let insertOptions = KeywordStages("PARTITION, TEMPORARY PARTITION | BY NAME, WITH LABEL | PROPERTIES")
    static let afterAssignment: [String] = list("WHERE, FROM")
    static let afterChangeSource: [String] = list("WHERE") + joinPhrases
    static let deleteTargets = KeywordPhrases("FROM, SQLBLACKLIST, BACKEND BLACKLIST, COMPUTE NODE BLACKLIST")
    static let afterDeleteTarget: [String] = list("WHERE, USING, PARTITION")

    static let loadClauses = KeywordStages("""
    DATA INFILE | NEGATIVE | INTO TABLE | PARTITION, TEMPORARY PARTITION | COLUMNS TERMINATED BY | ROWS TERMINATED BY | FORMAT AS | \
    COLUMNS FROM PATH AS | SET | WHERE
    """)
    static let loadOptions = KeywordStages("WITH BROKER, WITH RESOURCE | PROPERTIES")
    static let exportOptions = KeywordStages("PARTITION | TO | PROPERTIES | WITH BROKER")

    // MARK: Statements

    static let statementStarters: [String] = list("""
    SELECT, WITH, INSERT INTO, INSERT OVERWRITE, UPDATE, DELETE FROM, SHOW, DESC, DESCRIBE, EXPLAIN, EXPLAIN ANALYZE, EXPLAIN COSTS, \
    EXPLAIN VERBOSE, USE, SET, SET CATALOG, CREATE TABLE, CREATE VIEW, CREATE MATERIALIZED VIEW, CREATE DATABASE, \
    CREATE EXTERNAL CATALOG, CREATE INDEX, CREATE FUNCTION, CREATE ROUTINE LOAD, CREATE RESOURCE GROUP, CREATE USER, CREATE ROLE, \
    CREATE PIPE, ALTER TABLE, ALTER VIEW, ALTER MATERIALIZED VIEW, ALTER DATABASE, ALTER ROUTINE LOAD FOR, ALTER RESOURCE GROUP, \
    ALTER USER, ALTER SYSTEM, DROP TABLE, DROP VIEW, DROP MATERIALIZED VIEW, DROP DATABASE, DROP CATALOG, DROP INDEX, TRUNCATE TABLE, \
    REFRESH MATERIALIZED VIEW, REFRESH EXTERNAL TABLE, CANCEL REFRESH MATERIALIZED VIEW, CANCEL ALTER TABLE COLUMN FROM, CANCEL LOAD, \
    ANALYZE TABLE, ANALYZE FULL TABLE, ANALYZE PROFILE FROM, LOAD LABEL, PAUSE ROUTINE LOAD FOR, RESUME ROUTINE LOAD FOR, \
    STOP ROUTINE LOAD FOR, SUBMIT TASK, DROP TASK, EXPORT TABLE, BACKUP SNAPSHOT, RESTORE SNAPSHOT, RECOVER DATABASE, RECOVER TABLE, \
    RECOVER PARTITION, KILL, KILL QUERY, GRANT, REVOKE, EXECUTE AS, ADMIN SHOW REPLICA STATUS FROM, \
    ADMIN SHOW REPLICA DISTRIBUTION FROM, ADMIN SHOW FRONTEND CONFIG, ADMIN SET FRONTEND CONFIG, ADMIN REPAIR TABLE, \
    ADMIN CHECK TABLET, TRACE TIMES, TRACE LOGS, TRACE REASON, BEGIN, START TRANSACTION, COMMIT, ROLLBACK, SYNC, PREPARE, EXECUTE, \
    DEALLOCATE PREPARE, ADD SQLBLACKLIST, DELETE SQLBLACKLIST, CALL
    """)
    static let explainModes: Set<String> = words("ANALYZE COSTS LOGICAL SCHEDULER VERBOSE")
    static let explainable: [String] = list("""
    SELECT, WITH, ANALYZE, COSTS, VERBOSE, LOGICAL, SCHEDULER, INSERT INTO, INSERT OVERWRITE, UPDATE, DELETE FROM
    """)
    static let explained: [String] = list("SELECT, WITH, INSERT INTO, INSERT OVERWRITE, UPDATE, DELETE FROM")
    /// What TRACE traces.
    static let traced: [String] = list("SELECT, WITH")
    static let traceTargets = KeywordPhrases("TIMES, LOGS, REASON, VALUES, ALL")

    static let showTargets = KeywordPhrases("""
    TABLES, DATABASES, CATALOGS, MATERIALIZED VIEWS, CREATE TABLE, CREATE VIEW, CREATE MATERIALIZED VIEW, CREATE DATABASE, \
    CREATE CATALOG, CREATE ROUTINE LOAD, PARTITIONS FROM, TEMPORARY PARTITIONS FROM, TABLET, TABLET FROM, COLUMNS FROM, \
    FULL COLUMNS FROM, INDEX FROM, FULL TABLES, TEMPORARY TABLES, TABLE STATUS, DATA, DATA FROM, DATA DISTRIBUTION FROM, \
    PROCESSLIST, FULL PROCESSLIST, RUNNING QUERIES, PROFILELIST, VARIABLES, GLOBAL VARIABLES, SESSION VARIABLES, STATUS, LOAD, \
    LOAD ALL, LOAD WARNINGS, ROUTINE LOAD, ROUTINE LOAD TASK, ALL ROUTINE LOAD, STREAM LOAD, ALL STREAM LOAD, TRANSACTION, EXPORT, \
    DELETE, ALTER TABLE COLUMN, ALTER TABLE ROLLUP, ALTER TABLE OPTIMIZE, ALTER MATERIALIZED VIEW, FRONTENDS, BACKENDS, \
    COMPUTE NODES, BROKER, RESOURCES, RESOURCE GROUPS, RESOURCE GROUPS ALL, RESOURCE GROUP, USAGE RESOURCE GROUPS, WAREHOUSES, \
    NODES FROM WAREHOUSE, STORAGE VOLUMES, GRANTS, GRANTS FOR, ROLES, USERS, AUTHENTICATION, ALL AUTHENTICATION, PROPERTY, \
    PROPERTY FOR, PRIVILEGES, FUNCTIONS, FULL FUNCTIONS, GLOBAL FUNCTIONS, BUILTIN FUNCTIONS, STATS META, HISTOGRAM META, \
    ANALYZE STATUS, ANALYZE JOB, DYNAMIC PARTITION TABLES, COLLATION, CHARACTER SET, ENGINES, PIPES, DICTIONARY, BACKUP, RESTORE, \
    REPOSITORIES, SNAPSHOT ON, PLUGINS, PROC, SQLBLACKLIST, BACKEND BLACKLIST, COMPUTE NODE BLACKLIST, DATACACHE RULES, \
    SECURITY INTEGRATIONS, GROUP PROVIDERS, BASELINE, FAILPOINTS, WARNINGS, SCHEMAS, CREATE SCHEMA
    """)
    /// What `SHOW … FROM` shows of a table.
    static let showsOfTable: Set<String> = Set(list("""
    PARTITIONS FROM, TEMPORARY PARTITIONS FROM, TABLET FROM, COLUMNS FROM, FULL COLUMNS FROM, INDEX FROM, DATA FROM, \
    DATA DISTRIBUTION FROM
    """))
    /// What `SHOW … FROM db` lists of a database.
    static let showsOfDatabase: Set<String> = Set(list("""
    TABLES, FULL TABLES, TEMPORARY TABLES, TABLE STATUS, MATERIALIZED VIEWS, LOAD, LOAD ALL, LOAD WARNINGS, ROUTINE LOAD, \
    ALL ROUTINE LOAD, STREAM LOAD, ALL STREAM LOAD, TRANSACTION, EXPORT, DELETE, ALTER TABLE COLUMN, ALTER TABLE ROLLUP, \
    ALTER TABLE OPTIMIZE, ALTER MATERIALIZED VIEW, FUNCTIONS, FULL FUNCTIONS, DYNAMIC PARTITION TABLES, PIPES, BACKUP, RESTORE
    """))
    static let showsWithFilter: Set<String> = Set(list("""
    CATALOGS, VARIABLES, GLOBAL VARIABLES, SESSION VARIABLES, STATUS, COLLATION, CHARACTER SET, BUILTIN FUNCTIONS, GLOBAL FUNCTIONS, \
    STORAGE VOLUMES, WAREHOUSES, STATS META, HISTOGRAM META, ANALYZE STATUS, ANALYZE JOB, PROFILELIST
    """))
    /// Of those, the ones without LIKE.
    static let showsWithoutPattern: Set<String> = Set(list("""
    LOAD, LOAD ALL, LOAD WARNINGS, ROUTINE LOAD, ALL ROUTINE LOAD, STREAM LOAD, ALL STREAM LOAD, TRANSACTION, EXPORT, DELETE, \
    ALTER TABLE COLUMN, ALTER TABLE ROLLUP, ALTER TABLE OPTIMIZE, ALTER MATERIALIZED VIEW, BACKUP, RESTORE, PARTITIONS FROM, \
    DYNAMIC PARTITION TABLES, ANALYZE STATUS, \
    TEMPORARY PARTITIONS FROM, TABLET FROM
    """))
    static let showFilters: [String] = list("LIKE, WHERE")
    static let showDatabases: [String] = list("FROM, LIKE, WHERE")

    static let setScopes = KeywordPhrases("""
    CATALOG, GLOBAL, SESSION, ROLE, DEFAULT ROLE, PASSWORD, PROPERTY FOR, NAMES, WAREHOUSE, LOCAL, PROPERTY
    """)
    static let variableScopes = KeywordPhrases("SESSION, GLOBAL, LOCAL")
    static let roleChoices: [String] = list("ALL, NONE, DEFAULT")
    static let defaultRoleChoices: [String] = list("ALL, NONE")
    static let settingValues: [String] = list("DEFAULT, ON, OFF")
    /// Reserved words that are values of variables.
    static let settingWords: Set<String> = words("ALL ON")

    static let startTargets = KeywordPhrases("TRANSACTION, TRANSACTION WITH CONSISTENT SNAPSHOT")
    static let killTargets = KeywordPhrases("QUERY, CONNECTION, ANALYZE")
    static let beginOptions = KeywordPhrases("WORK, WITH LABEL")
    static let endOptions = KeywordPhrases("WORK")
    static let executeTargets = KeywordPhrases("AS")
    static let deallocateTargets = KeywordPhrases("PREPARE")
    static let addTargets = KeywordPhrases("SQLBLACKLIST, BACKEND BLACKLIST, COMPUTE NODE BLACKLIST")

    static let refreshTargets = KeywordPhrases("MATERIALIZED VIEW, EXTERNAL TABLE, DICTIONARY, CONNECTIONS")
    static let refreshOptions = KeywordStages("PARTITION START | END | FORCE | WITH SYNC MODE, WITH ASYNC MODE | WITH PRIORITY")
    static let cancelTargets = KeywordPhrases("""
    LOAD, REFRESH MATERIALIZED VIEW, ALTER TABLE COLUMN FROM, ALTER TABLE ROLLUP FROM, ALTER TABLE OPTIMIZE FROM, \
    ALTER MATERIALIZED VIEW FROM, EXPORT, BACKUP, RESTORE, DECOMMISSION BACKEND, COMPACTION, REFRESH DICTIONARY
    """)
    static let cancelsOfDatabase: Set<String> = Set(list("LOAD, EXPORT"))
    static let jobTargets = KeywordPhrases("ROUTINE LOAD FOR")
    static let taskOptions = KeywordStages("SCHEDULE START | SCHEDULE EVERY, EVERY | PROPERTIES | AS")
    static let taskStatements: [String] = list("INSERT INTO, INSERT OVERWRITE, CREATE TABLE")
    static let adminCommands = KeywordPhrases("""
    SHOW REPLICA STATUS FROM, SHOW REPLICA DISTRIBUTION FROM, SHOW FRONTEND CONFIG, SET FRONTEND CONFIG, \
    SET REPLICA STATUS PROPERTIES, REPAIR TABLE, CANCEL REPAIR TABLE, CHECK TABLET, EXECUTE ON
    """)
    static let analyzeTargets = KeywordPhrases("TABLE, FULL TABLE, SAMPLE TABLE, PROFILE FROM")
    static let analyzeOptions = KeywordStages("""
    ALL COLUMNS, PREDICATE COLUMNS, MULTIPLE COLUMNS | WITH SYNC MODE, WITH ASYNC MODE | PROPERTIES
    """)
    static let histogramOptions = KeywordPhrases("UPDATE HISTOGRAM ON, DROP HISTOGRAM ON")
    static let afterHistogram: [String] = list("WITH SYNC MODE, WITH ASYNC MODE, WITH, PROPERTIES")
    static let recoverTargets = KeywordPhrases("DATABASE, TABLE, PARTITION")
    static let snapshotTargets = KeywordPhrases("SNAPSHOT")

    static let privileges = KeywordPhrases("""
    SELECT, INSERT, UPDATE, DELETE, ALTER, DROP, EXPORT, REFRESH, USAGE, OPERATE, NODE, ALL, ALL PRIVILEGES, CREATE TABLE, CREATE VIEW, \
    CREATE MATERIALIZED VIEW, CREATE FUNCTION, CREATE DATABASE, CREATE EXTERNAL CATALOG, CREATE RESOURCE, CREATE RESOURCE GROUP, \
    CREATE WAREHOUSE, CREATE STORAGE VOLUME, CREATE GLOBAL FUNCTION, CREATE PIPE, REPOSITORY, BLACKLIST, FILE, PLUGIN, SECURITY, \
    GRANT, IMPERSONATE
    """)
    static let privilegeObjects = KeywordPhrases("""
    TABLE, ALL TABLES IN DATABASE, ALL TABLES IN ALL DATABASES, VIEW, ALL VIEWS IN DATABASE, MATERIALIZED VIEW, \
    ALL MATERIALIZED VIEWS IN DATABASE, DATABASE, ALL DATABASES, CATALOG, ALL CATALOGS, FUNCTION, GLOBAL FUNCTION, RESOURCE, \
    RESOURCE GROUP, STORAGE VOLUME, WAREHOUSE, SYSTEM, USER
    """)

    // MARK: Definitions

    static let createObjects = KeywordPhrases("""
    TABLE, VIEW, MATERIALIZED VIEW, DATABASE, EXTERNAL CATALOG, INDEX, FUNCTION, ROUTINE LOAD, PIPE, USER, ROLE, RESOURCE GROUP, \
    TABLE IF NOT EXISTS, OR REPLACE VIEW, VIEW IF NOT EXISTS, MATERIALIZED VIEW IF NOT EXISTS, DATABASE IF NOT EXISTS, SCHEMA, \
    SCHEMA IF NOT EXISTS, TEMPORARY TABLE, TEMPORARY TABLE IF NOT EXISTS, EXTERNAL TABLE, EXTERNAL TABLE IF NOT EXISTS, \
    GLOBAL FUNCTION, AGGREGATE FUNCTION, TABLE FUNCTION, OR REPLACE FUNCTION, OR REPLACE PIPE, EXTERNAL CATALOG IF NOT EXISTS, \
    USER IF NOT EXISTS, ROLE IF NOT EXISTS, RESOURCE, WAREHOUSE, STORAGE VOLUME, REPOSITORY, DICTIONARY, ANALYZE TABLE, \
    DATACACHE RULE, SECURITY INTEGRATION, GROUP PROVIDER, FILE
    """)
    static let alterObjects = KeywordPhrases("""
    TABLE, MATERIALIZED VIEW, VIEW, DATABASE, CATALOG, ROUTINE LOAD FOR, LOAD FOR, RESOURCE GROUP, RESOURCE, WAREHOUSE, \
    STORAGE VOLUME, USER, ROLE, PIPE, SECURITY INTEGRATION, GROUP PROVIDER, SYSTEM
    """)
    static let systemActions = KeywordPhrases("""
    ADD BACKEND, ADD COMPUTE NODE, ADD FOLLOWER, ADD OBSERVER, ADD BROKER, DROP BACKEND, DROP COMPUTE NODE, DROP FOLLOWER, \
    DROP OBSERVER, DECOMMISSION BACKEND, MODIFY BACKEND, CREATE IMAGE
    """)
    static let dropObjects = KeywordPhrases("""
    TABLE, VIEW, MATERIALIZED VIEW, DATABASE, CATALOG, INDEX, FUNCTION, TASK, PIPE, USER, ROLE, TABLE IF EXISTS, VIEW IF EXISTS, \
    MATERIALIZED VIEW IF EXISTS, DATABASE IF EXISTS, SCHEMA, SCHEMA IF EXISTS, CATALOG IF EXISTS, TASK IF EXISTS, PIPE IF EXISTS, \
    USER IF EXISTS, ROLE IF EXISTS, TEMPORARY TABLE, TEMPORARY TABLE IF EXISTS, GLOBAL FUNCTION, RESOURCE, RESOURCE GROUP, \
    WAREHOUSE, STORAGE VOLUME, REPOSITORY, DICTIONARY, STATS, MULTIPLE COLUMNS STATS, ANALYZE, ALL ANALYZE JOB, DATACACHE RULE, \
    SECURITY INTEGRATION, GROUP PROVIDER, FILE
    """)
    static let ifNotExists = KeywordPhrases("IF NOT EXISTS")
    static let indexOptions = KeywordStages("USING BITMAP, USING GIN, USING NGRAMBF, USING VECTOR | COMMENT")
    static let objectOptions = KeywordStages("COMMENT | PROPERTIES")
    static let resourceGroupOptions = KeywordStages("TO | WITH")
    static let accountOptions = KeywordStages("IDENTIFIED BY, IDENTIFIED WITH | DEFAULT ROLE | PROPERTIES")
    static let functionOptions = KeywordStages("PROPERTIES")
    static let viewOptions = KeywordStages("COMMENT | SECURITY INVOKER, SECURITY NONE | AS")
    static let alterViewActions = KeywordStages("AS, SET SECURITY INVOKER, SET SECURITY NONE, ADD DIALECT, MODIFY DIALECT")
    static let alterDatabaseActions = KeywordStages("RENAME, SET DATA QUOTA, SET REPLICA QUOTA")
    static let alterMaterializedViewActions = KeywordPhrases("ACTIVE, INACTIVE, REFRESH ASYNC, REFRESH MANUAL, RENAME, SET, SWAP WITH")
    /// What is loaded and how: separated by commas, before the rest.
    static let routineLoadProperties = KeywordPhrases("""
    COLUMNS TERMINATED BY, ROWS TERMINATED BY, COLUMNS, WHERE, PARTITION, TEMPORARY PARTITION
    """)
    static let routineLoadOptions = KeywordStages("PROPERTIES | FROM KAFKA, FROM PULSAR")

    /// How an AGGREGATE KEY table merges a value column stands among the attributes.
    static let columnAttributes = KeywordStages("""
    KEY | SUM, MAX, MIN, REPLACE, REPLACE_IF_NOT_NULL, BITMAP_UNION, HLL_UNION, PERCENTILE_UNION, AGG_STATE_UNION | NOT NULL, NULL | \
    DEFAULT, DEFAULT CURRENT_TIMESTAMP, AUTO_INCREMENT, AS | COMMENT
    """)
    /// Those suggested first: the others are for aggregate tables.
    static let commonAttributes: [String] = list("NOT NULL, NULL, DEFAULT, DEFAULT CURRENT_TIMESTAMP, AUTO_INCREMENT, COMMENT")
    static let columnPlaces: [String] = list("AFTER, FIRST")
    static let columnDefaults: [String] = list("NULL, CURRENT_TIMESTAMP")
    static let tableOptions = KeywordPhrases("""
    DUPLICATE KEY, PRIMARY KEY, AGGREGATE KEY, UNIQUE KEY, PARTITION BY, DISTRIBUTED BY HASH, PROPERTIES, COMMENT, ENGINE =, \
    PARTITION BY RANGE, PARTITION BY LIST, DISTRIBUTED BY RANDOM, BUCKETS, ORDER BY, ROLLUP, AS
    """)
    /// The clauses of CREATE TABLE have an order; those of a materialized view none but that COMMENT comes first.
    private static let tableOptionStages = KeywordStages("""
    ENGINE = | DUPLICATE KEY, PRIMARY KEY, AGGREGATE KEY, UNIQUE KEY | COMMENT | \
    PARTITION BY, PARTITION BY RANGE, PARTITION BY LIST | DISTRIBUTED BY HASH, DISTRIBUTED BY RANDOM | BUCKETS | ORDER BY | ROLLUP | \
    PROPERTIES | AS
    """)
    static let materializedViewOptions = KeywordPhrases("""
    REFRESH ASYNC, REFRESH MANUAL, REFRESH IMMEDIATE, REFRESH DEFERRED, PARTITION BY, DISTRIBUTED BY HASH, DISTRIBUTED BY RANDOM, \
    BUCKETS, ORDER BY, PROPERTIES, COMMENT, AS, REFRESH ASYNC START, REFRESH ASYNC EVERY, EVERY
    """)

    /// The clauses that may stand first.
    static func firstOptions(of kind: CompletionPosition.Properties) -> [String] {
        let phrases = kind == .table ? tableOptions : materializedViewOptions
        return phrases.texts.filter { $0 != "BUCKETS" && $0 != "EVERY" }
    }

    /// What may follow the clause `option`, `read` being all so far: BUCKETS only right after the distribution.
    static func options(after option: String, read: Set<String>, of kind: CompletionPosition.Properties) -> [String] {
        let opener: [String] = option.hasPrefix("DISTRIBUTED") ? ["BUCKETS"] : option == "REFRESH ASYNC START" ? ["EVERY"] : []
        guard kind == .table else {
            if !opener.isEmpty, option != "DISTRIBUTED BY HASH", option != "DISTRIBUTED BY RANDOM" { return opener }
            let starts = Set(read.compactMap { $0.split(separator: " ").first })
            return opener + firstOptions(of: kind).filter { (other: String) -> Bool in
                guard other != "COMMENT", let start = other.split(separator: " ").first else { return false }
                return !starts.contains(start)
            }
        }
        let later = Set(tableOptionStages.after(option))
        return opener + firstOptions(of: kind).filter(later.contains)
    }

    /// Functions a partition can be made by.
    static let partitionings: [String] = list("RANGE, LIST")
    static let partitionDefinitions: [String] = list("PARTITION, START")
    static let partitionValues = KeywordPhrases("VALUES LESS THAN MAXVALUE, VALUES LESS THAN, VALUES IN, VALUES")
    static let rangeValues = KeywordPhrases("VALUES LESS THAN, VALUES LESS THAN MAXVALUE, VALUES")
    static let listValues = KeywordPhrases("VALUES IN")

    /// Not together with other actions.
    private static let soleAlterTableActions: Set<String> = Set(list("ADD ROLLUP, DROP ROLLUP, RENAME ROLLUP"))
    static let furtherAlterTableActions = KeywordPhrases(alterTableActions.texts.filter { !soleAlterTableActions.contains($0) })
    static let alterTableActions = KeywordPhrases("""
    ADD COLUMN, DROP COLUMN, MODIFY COLUMN, RENAME COLUMN, ADD PARTITION, DROP PARTITION, MODIFY PARTITION, RENAME PARTITION, SET, \
    RENAME, SWAP WITH, REPLACE PARTITION, ADD INDEX, DROP INDEX, ADD ROLLUP, DROP ROLLUP, RENAME ROLLUP, ADD PARTITIONS, \
    DROP PARTITIONS, ADD TEMPORARY PARTITION, DROP TEMPORARY PARTITION, COMMENT =, ORDER BY, DISTRIBUTED BY HASH, \
    DISTRIBUTED BY RANDOM, PARTITION BY, COMPACT, CUMULATIVE COMPACT, BASE COMPACT, CREATE BRANCH, CREATE TAG, DROP BRANCH, DROP TAG, \
    EXECUTE
    """)
}

/// The clauses of a statement in the order the grammar has them, each at most once.
struct KeywordStages: Sendable {
    let phrases: KeywordPhrases
    private let stages: [String: Int]

    /// `A | B, C | D`: A, then B or C, then D.
    init(_ text: String) {
        let groups = text.components(separatedBy: "|").map { (group: String) -> [String] in CompletionKeywords.list(group) }
        phrases = KeywordPhrases(Array(groups.joined()))
        var stages: [String: Int] = [:]
        for (stage, group) in groups.enumerated() {
            for phrase in group { stages[phrase] = stage }
        }
        self.stages = stages
    }

    /// What may follow `phrase`.
    func after(_ phrase: String) -> [String] {
        guard let stage = stages[phrase] else { return phrases.texts }
        return phrases.texts.filter { (stages[$0] ?? 0) > stage }
    }
}

/// Phrases of a fixed grammar, with their words, to be matched word by word.
struct KeywordPhrases: Sendable {
    let texts: [String]
    let words: [[String]]
    /// The first word of every phrase.
    let starts: Set<String>

    init(_ text: String) {
        self.init(CompletionKeywords.list(text))
    }

    init(_ phrases: [String]) {
        texts = phrases
        words = phrases.map { (phrase: String) -> [String] in phrase.split(separator: " ").map(String.init) }
        starts = Set(words.compactMap(\.first))
    }
}
