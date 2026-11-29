import Foundation

/// StarRocks' words for completion, by the place they may stand in: data only. Every phrase was checked against the
/// parser of 4.1.7 (the integration test "Completion vocabulary" repeats that), so words of other dialects (NATURAL JOIN,
/// ILIKE, XOR, GROUP BY ALL, named windows, WITHIN GROUP, …) are missing on purpose. Likeliest first in each list.
enum StarRocksCompletionVocabulary {
    // MARK: Statements

    static let statementStarters = phrases("""
        SELECT, WITH, INSERT INTO, INSERT OVERWRITE, UPDATE, DELETE FROM, SHOW, DESC, DESCRIBE, EXPLAIN,
        EXPLAIN ANALYZE, EXPLAIN COSTS, EXPLAIN VERBOSE, USE, SET, SET CATALOG, CREATE TABLE, CREATE VIEW,
        CREATE MATERIALIZED VIEW, CREATE DATABASE, CREATE EXTERNAL CATALOG, CREATE INDEX, CREATE FUNCTION,
        CREATE ROUTINE LOAD, CREATE RESOURCE GROUP, CREATE USER, CREATE ROLE, CREATE PIPE, ALTER TABLE, ALTER VIEW,
        ALTER MATERIALIZED VIEW, ALTER DATABASE, ALTER ROUTINE LOAD FOR, ALTER RESOURCE GROUP, ALTER USER,
        ALTER SYSTEM, DROP TABLE, DROP VIEW, DROP MATERIALIZED VIEW, DROP DATABASE, DROP CATALOG, DROP INDEX,
        TRUNCATE TABLE, REFRESH MATERIALIZED VIEW, REFRESH EXTERNAL TABLE, CANCEL REFRESH MATERIALIZED VIEW,
        CANCEL ALTER TABLE COLUMN FROM, CANCEL LOAD, ANALYZE TABLE, ANALYZE FULL TABLE, ANALYZE PROFILE FROM,
        LOAD LABEL, PAUSE ROUTINE LOAD FOR, RESUME ROUTINE LOAD FOR, STOP ROUTINE LOAD FOR, SUBMIT TASK, DROP TASK,
        EXPORT TABLE, BACKUP SNAPSHOT, RESTORE SNAPSHOT, RECOVER DATABASE, RECOVER TABLE, RECOVER PARTITION, KILL,
        KILL QUERY, GRANT, REVOKE, EXECUTE AS, ADMIN SHOW REPLICA STATUS FROM, ADMIN SHOW REPLICA DISTRIBUTION FROM,
        ADMIN SHOW FRONTEND CONFIG, ADMIN SET FRONTEND CONFIG, ADMIN REPAIR TABLE, ADMIN CHECK TABLET, TRACE TIMES,
        TRACE LOGS, TRACE REASON, BEGIN, START TRANSACTION, COMMIT, ROLLBACK, SYNC, PREPARE, EXECUTE,
        DEALLOCATE PREPARE, ADD SQLBLACKLIST, DELETE SQLBLACKLIST, CALL
        """)

    /// After a leading `EXPLAIN`, besides a table.
    static let explainable = phrases("""
        SELECT, WITH, ANALYZE, COSTS, VERBOSE, LOGICAL, SCHEDULER, INSERT INTO, INSERT OVERWRITE, UPDATE, DELETE FROM
        """)

    static let showTargets = phrases("""
        TABLES, DATABASES, CATALOGS, MATERIALIZED VIEWS, CREATE TABLE, CREATE VIEW, CREATE MATERIALIZED VIEW,
        CREATE DATABASE, CREATE CATALOG, CREATE ROUTINE LOAD, PARTITIONS FROM, TEMPORARY PARTITIONS FROM, TABLET,
        TABLET FROM, COLUMNS FROM, FULL COLUMNS FROM, INDEX FROM, FULL TABLES, TEMPORARY TABLES, TABLE STATUS,
        TABLE STATUS FROM, DATA, DATA FROM, DATA DISTRIBUTION FROM, PROCESSLIST, FULL PROCESSLIST, RUNNING QUERIES,
        PROFILELIST, VARIABLES, VARIABLES LIKE, GLOBAL VARIABLES, STATUS, LOAD, LOAD FROM, LOAD ALL, LOAD WARNINGS,
        ROUTINE LOAD, ROUTINE LOAD FOR, ROUTINE LOAD TASK, ALL ROUTINE LOAD, STREAM LOAD, ALL STREAM LOAD,
        TRANSACTION, EXPORT, DELETE, ALTER TABLE COLUMN, ALTER TABLE ROLLUP, ALTER TABLE OPTIMIZE,
        ALTER MATERIALIZED VIEW, FRONTENDS, BACKENDS, COMPUTE NODES, BROKER, RESOURCES, RESOURCE GROUPS,
        RESOURCE GROUPS ALL, RESOURCE GROUP, USAGE RESOURCE GROUPS, WAREHOUSES, NODES FROM WAREHOUSE, STORAGE VOLUMES,
        GRANTS, GRANTS FOR, ROLES, USERS, AUTHENTICATION, ALL AUTHENTICATION, PROPERTY, PROPERTY FOR, PRIVILEGES,
        FUNCTIONS, FULL FUNCTIONS, GLOBAL FUNCTIONS, BUILTIN FUNCTIONS, STATS META, HISTOGRAM META, ANALYZE STATUS,
        ANALYZE JOB, DYNAMIC PARTITION TABLES, DYNAMIC PARTITION TABLES FROM, COLLATION, CHARACTER SET, ENGINES,
        PIPES, DICTIONARY, BACKUP, RESTORE, REPOSITORIES, SNAPSHOT ON, PLUGINS, PROC, SQLBLACKLIST, BACKEND BLACKLIST,
        COMPUTE NODE BLACKLIST, DATACACHE RULES, SECURITY INTEGRATIONS, GROUP PROVIDERS, BASELINE, FAILPOINTS,
        WARNINGS
        """)

    static let createObjects = phrases("""
        TABLE, TABLE IF NOT EXISTS, TEMPORARY TABLE, EXTERNAL TABLE, VIEW, OR REPLACE VIEW, MATERIALIZED VIEW,
        MATERIALIZED VIEW IF NOT EXISTS, DATABASE, DATABASE IF NOT EXISTS, EXTERNAL CATALOG, INDEX, FUNCTION,
        GLOBAL FUNCTION, AGGREGATE FUNCTION, TABLE FUNCTION, ROUTINE LOAD, PIPE, USER, ROLE, RESOURCE, RESOURCE GROUP,
        WAREHOUSE, STORAGE VOLUME, REPOSITORY, DICTIONARY, ANALYZE TABLE, DATACACHE RULE, SECURITY INTEGRATION,
        GROUP PROVIDER, FILE
        """)

    static let alterObjects = phrases("""
        TABLE, MATERIALIZED VIEW, VIEW, DATABASE, CATALOG, ROUTINE LOAD FOR, LOAD FOR, RESOURCE GROUP, RESOURCE,
        WAREHOUSE, STORAGE VOLUME, USER, ROLE, PIPE, SECURITY INTEGRATION, GROUP PROVIDER, SYSTEM, SYSTEM ADD BACKEND,
        SYSTEM ADD COMPUTE NODE, SYSTEM ADD FOLLOWER, SYSTEM ADD OBSERVER, SYSTEM ADD BROKER, SYSTEM DROP BACKEND,
        SYSTEM DROP COMPUTE NODE, SYSTEM DROP FOLLOWER, SYSTEM DROP OBSERVER, SYSTEM DECOMMISSION BACKEND,
        SYSTEM MODIFY BACKEND, SYSTEM CREATE IMAGE
        """)

    static let dropObjects = phrases("""
        TABLE, TABLE IF EXISTS, TEMPORARY TABLE, VIEW, VIEW IF EXISTS, MATERIALIZED VIEW, MATERIALIZED VIEW IF EXISTS,
        DATABASE, DATABASE IF EXISTS, CATALOG, INDEX, FUNCTION, GLOBAL FUNCTION, TASK, PIPE, USER, ROLE, RESOURCE,
        RESOURCE GROUP, WAREHOUSE, STORAGE VOLUME, REPOSITORY, DICTIONARY, STATS, MULTIPLE COLUMNS STATS, ANALYZE,
        ALL ANALYZE JOB, DATACACHE RULE, SECURITY INTEGRATION, GROUP PROVIDER, FILE
        """)

    static let refreshObjects = phrases("MATERIALIZED VIEW, EXTERNAL TABLE, DICTIONARY, CONNECTIONS")

    static let cancelObjects = phrases("""
        LOAD, REFRESH MATERIALIZED VIEW, ALTER TABLE COLUMN FROM, ALTER TABLE ROLLUP FROM, ALTER TABLE OPTIMIZE FROM,
        ALTER MATERIALIZED VIEW FROM, EXPORT, BACKUP, RESTORE, DECOMMISSION BACKEND, COMPACTION, REFRESH DICTIONARY
        """)

    static let adminCommands = phrases("""
        SHOW REPLICA STATUS FROM, SHOW REPLICA DISTRIBUTION FROM, SHOW FRONTEND CONFIG, SET FRONTEND CONFIG,
        SET REPLICA STATUS PROPERTIES, REPAIR TABLE, CANCEL REPAIR TABLE, CHECK TABLET, EXECUTE ON,
        SET AUTOMATED CLUSTER SNAPSHOT ON
        """)

    static let analyzeTargets = phrases("TABLE, FULL TABLE, SAMPLE TABLE, PROFILE FROM")

    static let setTargets = phrases("""
        CATALOG, GLOBAL, SESSION, ROLE, DEFAULT ROLE, PASSWORD, PASSWORD FOR, PROPERTY FOR, NAMES, WAREHOUSE
        """)

    static let killTargets = phrases("QUERY, CONNECTION, ANALYZE")

    static let recoverObjects = phrases("DATABASE, TABLE, PARTITION")

    static let alterTableActions = phrases("""
        ADD COLUMN, ADD PARTITION, ADD PARTITIONS, ADD TEMPORARY PARTITION, ADD ROLLUP, ADD INDEX, DROP COLUMN,
        DROP PARTITION, DROP PARTITIONS, DROP TEMPORARY PARTITION, DROP ROLLUP, DROP INDEX, MODIFY COLUMN,
        MODIFY PARTITION, RENAME, RENAME COLUMN, RENAME PARTITION, RENAME ROLLUP, COMMENT =, SET, SWAP WITH,
        REPLACE PARTITION, ORDER BY, DISTRIBUTED BY, PARTITION BY, COMPACT, CUMULATIVE COMPACT, BASE COMPACT,
        CREATE BRANCH, CREATE TAG, DROP BRANCH, DROP TAG, EXECUTE
        """)

    static let alterMaterializedViewActions = phrases("""
        ACTIVE, INACTIVE, REFRESH ASYNC, REFRESH MANUAL, RENAME, SET, SWAP WITH
        """)

    static let alterViewActions = phrases("AS, SET SECURITY, ADD DIALECT, MODIFY DIALECT")

    static let alterDatabaseActions = phrases("RENAME, SET DATA QUOTA, SET REPLICA QUOTA")

    static let materializedViewRefreshOptions = phrases("""
        PARTITION, FORCE, WITH SYNC MODE, WITH ASYNC MODE, WITH PRIORITY
        """)

    static let analyzeOptions = phrases("""
        UPDATE HISTOGRAM ON, DROP HISTOGRAM ON, ALL COLUMNS, PREDICATE COLUMNS, MULTIPLE COLUMNS, WITH SYNC MODE,
        WITH ASYNC MODE, PROPERTIES
        """)

    // MARK: CREATE TABLE and CREATE MATERIALIZED VIEW

    /// After the column list of `CREATE TABLE`.
    static let tableOptions = phrases("""
        ENGINE =, DUPLICATE KEY, PRIMARY KEY, AGGREGATE KEY, UNIQUE KEY, COMMENT, PARTITION BY, PARTITION BY RANGE,
        PARTITION BY LIST, DISTRIBUTED BY HASH, DISTRIBUTED BY RANDOM, BUCKETS, ORDER BY, ROLLUP, PROPERTIES,
        AS SELECT, LIKE
        """)

    static let materializedViewOptions = phrases("""
        COMMENT, REFRESH ASYNC, REFRESH ASYNC START, REFRESH ASYNC EVERY, REFRESH MANUAL, REFRESH IMMEDIATE,
        REFRESH DEFERRED, PARTITION BY, DISTRIBUTED BY HASH, DISTRIBUTED BY RANDOM, BUCKETS, ORDER BY, PROPERTIES,
        AS SELECT
        """)

    static let engines = phrases("OLAP, HIVE, ICEBERG, HUDI, JDBC, MYSQL, ELASTICSEARCH, FILE")

    static let columnAttributes = phrases("""
        NOT NULL, NULL, DEFAULT, DEFAULT CURRENT_TIMESTAMP, AUTO_INCREMENT, KEY, COMMENT, AS
        """)

    /// How an AGGREGATE KEY table merges a value column.
    static let aggregateTypes = phrases("""
        SUM, MAX, MIN, REPLACE, REPLACE_IF_NOT_NULL, BITMAP_UNION, HLL_UNION, PERCENTILE_UNION, AGG_STATE_UNION
        """)

    static let indexTypes = phrases("BITMAP, GIN, NGRAMBF, VECTOR")

    static let partitionValues = phrases("VALUES LESS THAN, VALUES LESS THAN MAXVALUE, VALUES IN")

    static let dataTypes = phrases("""
        BIGINT, INT, VARCHAR, STRING, DATE, DATETIME, DECIMAL, DOUBLE, FLOAT, BOOLEAN, TINYINT, SMALLINT, LARGEINT,
        CHAR, JSON, VARIANT, ARRAY, MAP, STRUCT, BITMAP, HLL, PERCENTILE, VARBINARY, BINARY, TIME, DECIMAL32,
        DECIMAL64, DECIMAL128, DECIMAL256, INTEGER, NUMERIC, TEXT
        """)

    /// Keys of a table's `PROPERTIES (…)`.
    static let tableProperties = phrases("""
        replication_num, storage_medium, storage_cooldown_time, storage_cooldown_ttl, dynamic_partition.enable,
        dynamic_partition.time_unit, dynamic_partition.time_zone, dynamic_partition.start, dynamic_partition.end,
        dynamic_partition.prefix, dynamic_partition.buckets, dynamic_partition.history_partition_num,
        dynamic_partition.hot_partition_num, dynamic_partition.start_day_of_week,
        dynamic_partition.start_day_of_month, dynamic_partition.replication_num, partition_live_number, partition_ttl,
        partition_retention_condition, bloom_filter_columns, bloom_filter_fpp, colocate_with, compression,
        enable_persistent_index, persistent_index_type, write_quorum, replicated_storage, fast_schema_evolution,
        unique_constraints, foreign_key_constraints, bucket_size, mutable_bucket_num, storage_type, storage_volume,
        datacache.enable, datacache.partition_duration, enable_async_write_back, labels.location, binlog_enable,
        binlog_ttl_second, binlog_max_size, primary_index_cache_expire_sec, base_compaction_forbidden_time_ranges,
        time_drift_constraint, flat_json.enable, flat_json.null.factor, flat_json.sparsity.factor,
        flat_json.column.max, file_bundling
        """)

    /// Keys of a materialized view's `PROPERTIES (…)`.
    static let materializedViewProperties = phrases("""
        replication_num, storage_medium, storage_cooldown_time, partition_ttl, partition_ttl_number,
        partition_retention_condition, partition_refresh_number, partition_refresh_strategy,
        auto_refresh_partitions_limit, excluded_trigger_tables, excluded_refresh_tables, mv_rewrite_staleness_second,
        enable_query_rewrite, query_rewrite_consistency, force_external_table_query_rewrite,
        transparent_mv_rewrite_mode, resource_group, session.enable_spill, session.query_timeout, unique_constraints,
        foreign_key_constraints, colocate_with, bloom_filter_columns, compression, labels.location
        """)

    // MARK: Queries

    static let selectModifiers = phrases("DISTINCT, ALL")

    static let joins = phrases("""
        JOIN, LEFT JOIN, INNER JOIN, RIGHT JOIN, FULL OUTER JOIN, CROSS JOIN, LEFT SEMI JOIN, LEFT ANTI JOIN,
        RIGHT SEMI JOIN, RIGHT ANTI JOIN, LEFT OUTER JOIN, RIGHT OUTER JOIN, FULL JOIN, NULL AWARE LEFT ANTI JOIN,
        ASOF JOIN, ASOF LEFT JOIN
        """)

    /// In brackets after a JOIN: `JOIN [BROADCAST]`.
    static let joinHints = phrases("BROADCAST, SHUFFLE, BUCKET, COLOCATE")

    /// What may follow a table reference (besides an alias and `joins`).
    static let afterTable = phrases("""
        WHERE, GROUP BY, ORDER BY, LIMIT, HAVING, QUALIFY, UNION ALL, UNION, INTERSECT, EXCEPT, MINUS, AS, ON, USING,
        PARTITION, TEMPORARY PARTITION, TABLET, FOR VERSION AS OF, FOR TIMESTAMP AS OF, PIVOT, INTO OUTFILE
        """)

    /// Where a table may stand.
    static let tableSources = phrases("UNNEST, LATERAL UNNEST, TABLE, FILES")

    static let groupings = phrases("ROLLUP, CUBE, GROUPING SETS")

    static let setOperators = phrases("UNION ALL, UNION, UNION DISTINCT, INTERSECT, EXCEPT, MINUS")

    static let sortOrders = phrases("ASC, DESC, NULLS FIRST, NULLS LAST")

    /// After a complete operand.
    static let operators = phrases("""
        AND, OR, IN, NOT IN, IS NULL, IS NOT NULL, LIKE, NOT LIKE, BETWEEN, NOT BETWEEN, REGEXP, RLIKE, DIV, MOD,
        MATCH, MATCH_ANY, MATCH_ALL
        """)

    /// Where an operand may start.
    static let operands = phrases("""
        CASE, NOT, EXISTS, NOT EXISTS, INTERVAL, NULL, TRUE, FALSE, DATE
        """)

    static let caseParts = phrases("WHEN, THEN, ELSE, END")

    static let windowClauses = phrases("PARTITION BY, ORDER BY, ROWS BETWEEN, RANGE BETWEEN")

    static let windowFrame = phrases("""
        UNBOUNDED PRECEDING, CURRENT ROW, UNBOUNDED FOLLOWING, PRECEDING, FOLLOWING, AND
        """)

    /// In a function's arguments, after its expression.
    static let argumentModifiers = phrases("ORDER BY, SEPARATOR, IGNORE NULLS")

    /// After a call.
    static let afterCall = phrases("OVER, FILTER, IGNORE NULLS")

    /// `INTERVAL 1 |`.
    static let intervalUnits = phrases("""
        DAY, HOUR, MINUTE, SECOND, WEEK, MONTH, QUARTER, YEAR, MILLISECOND, MICROSECOND
        """)

    /// `EXTRACT(|`.
    static let extractUnits = phrases("""
        YEAR, QUARTER, MONTH, WEEK, DAY, HOUR, MINUTE, SECOND, DAYOFWEEK, DAYOFYEAR
        """)

    /// `TIMESTAMPDIFF(|`, `TIMESTAMPADD(|`.
    static let timestampUnits = phrases("DAY, HOUR, MINUTE, SECOND, WEEK, MONTH, YEAR, MILLISECOND")

    /// Functions written without parentheses.
    static let bareFunctions = phrases("""
        CURRENT_DATE, CURRENT_TIMESTAMP, CURRENT_TIME, LOCALTIME, LOCALTIMESTAMP, CURRENT_USER, CURRENT_ROLE,
        CURRENT_GROUP, CURRENT_WAREHOUSE
        """)

    // MARK: Writes

    static let afterInsertTarget = phrases("""
        VALUES, SELECT, WITH, BY NAME, PARTITION, TEMPORARY PARTITION, WITH LABEL, PROPERTIES
        """)

    static let afterDeleteTarget = phrases("WHERE, USING, PARTITION")

    // MARK: Privileges

    static let privileges = phrases("""
        SELECT, INSERT, UPDATE, DELETE, ALTER, DROP, EXPORT, REFRESH, USAGE, OPERATE, NODE, ALL, ALL PRIVILEGES,
        CREATE TABLE, CREATE VIEW, CREATE MATERIALIZED VIEW, CREATE FUNCTION, CREATE DATABASE,
        CREATE EXTERNAL CATALOG, CREATE RESOURCE, CREATE RESOURCE GROUP, CREATE WAREHOUSE, CREATE STORAGE VOLUME,
        CREATE GLOBAL FUNCTION, CREATE PIPE, REPOSITORY, BLACKLIST, FILE, PLUGIN, SECURITY, GRANT, IMPERSONATE
        """)

    /// `GRANT … ON |`.
    static let privilegeObjects = phrases("""
        TABLE, ALL TABLES IN DATABASE, ALL TABLES IN ALL DATABASES, VIEW, ALL VIEWS IN DATABASE, MATERIALIZED VIEW,
        ALL MATERIALIZED VIEWS IN DATABASE, DATABASE, ALL DATABASES, CATALOG, ALL CATALOGS, FUNCTION, GLOBAL FUNCTION,
        RESOURCE, RESOURCE GROUP, STORAGE VOLUME, WAREHOUSE, SYSTEM, USER
        """)

    // MARK: Names

    /// Words that must be back-quoted as names: what 4.1.7's parser refuses as one, and what `SQLKeywords.reserved` quotes
    /// besides (non-reserved words that other clauses start with).
    static let reservedWords: Set<String> = SQLKeywords.reserved.union(words("""
        ARRAY ASOF BITMAP BITSHIFTLEFT BITSHIFTRIGHT BITSHIFTRIGHTLOGICAL BOTH CHARACTER CHECK COLLATE COMPACTION CONVERT
        CUBE CURRENT_DATE CURRENT_GROUP CURRENT_ROLE CURRENT_TIME CURRENT_TIMESTAMP CURRENT_USER CURRENT_WAREHOUSE
        DECIMAL128 DECIMAL256 DECIMAL32 DECIMAL64 DECIMALV2 DEFERRED DENSE_RANK DIV DUAL FILES FIRST_VALUE FORCE GIN
        GROUPING GROUPING_ID GROUPS HLL IGNORE IMMEDIATE INFILE INTEGER INVOKER JSON LAG LAST_VALUE LATERAL LEAD
        LOCALTIME LOCALTIMESTAMP MICROSECOND MILLISECOND MOD NTILE OPTIMIZE OUTFILE PERCENTILE PREPARE PROCEDURE READ
        RELEASE ROW_NUMBER SCHEMA SCHEMAS SET_VAR TERMINATED TEXT UNSIGNED
        """))

    // MARK: -

    /// Every list of keywords, for tests.
    static let lists: [(name: String, words: [String])] = [
        ("statementStarters", statementStarters), ("explainable", explainable), ("showTargets", showTargets),
        ("createObjects", createObjects), ("alterObjects", alterObjects), ("dropObjects", dropObjects),
        ("refreshObjects", refreshObjects), ("cancelObjects", cancelObjects), ("adminCommands", adminCommands),
        ("analyzeTargets", analyzeTargets), ("setTargets", setTargets), ("killTargets", killTargets),
        ("recoverObjects", recoverObjects), ("alterTableActions", alterTableActions),
        ("alterMaterializedViewActions", alterMaterializedViewActions), ("alterViewActions", alterViewActions),
        ("alterDatabaseActions", alterDatabaseActions), ("materializedViewRefreshOptions", materializedViewRefreshOptions),
        ("analyzeOptions", analyzeOptions), ("tableOptions", tableOptions), ("materializedViewOptions", materializedViewOptions),
        ("engines", engines), ("columnAttributes", columnAttributes), ("aggregateTypes", aggregateTypes), ("indexTypes", indexTypes),
        ("partitionValues", partitionValues), ("dataTypes", dataTypes), ("selectModifiers", selectModifiers), ("joins", joins),
        ("joinHints", joinHints), ("afterTable", afterTable), ("tableSources", tableSources), ("groupings", groupings),
        ("setOperators", setOperators), ("sortOrders", sortOrders), ("operators", operators), ("operands", operands),
        ("caseParts", caseParts), ("windowClauses", windowClauses), ("windowFrame", windowFrame),
        ("argumentModifiers", argumentModifiers), ("afterCall", afterCall), ("intervalUnits", intervalUnits),
        ("extractUnits", extractUnits), ("timestampUnits", timestampUnits), ("bareFunctions", bareFunctions),
        ("afterInsertTarget", afterInsertTarget), ("afterDeleteTarget", afterDeleteTarget), ("privileges", privileges),
        ("privilegeObjects", privilegeObjects),
    ]

    /// Phrases separated by commas, over any number of lines.
    private static func phrases(_ text: String) -> [String] {
        text.split(separator: ",").map { (phrase: Substring) -> String in phrase.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    private static func words(_ text: String) -> Set<String> {
        Set(text.split(whereSeparator: \.isWhitespace).map(String.init))
    }
}
