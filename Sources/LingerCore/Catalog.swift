import Foundation

/// What kind of thing a column holds. It decides how a value is shown, compared and written.
public enum ValueKind: String, Codable, Sendable {
    case text, number, flag, moment, day, time, uuid, json, bytes, list, choice, other

    public init(type: String) {
        let name = type.prefix { $0 != "(" }.trimmingCharacters(in: .whitespaces)
        if type.hasSuffix("[]") { self = .list; return }
        switch name {
        case "bigint", "integer", "smallint", "numeric", "real", "double precision", "oid": self = .number
        case "text", "character varying", "character", "name", "citext", "\"char\"", "xml": self = .text
        case "boolean": self = .flag
        case "timestamp", "timestamp with time zone", "timestamp without time zone": self = .moment
        case "date": self = .day
        case "time", "time with time zone", "time without time zone": self = .time
        case "uuid": self = .uuid
        case "json", "jsonb": self = .json
        case "bytea": self = .bytes
        default: self = type.hasPrefix("timestamp(") ? .moment : type.hasPrefix("time(") ? .time : .other
        }
    }
}

/// The names the server uses for its own types, for results that don't come from a table.
public func typeName(_ id: UInt32) -> String? { builtIn[id] }
private let builtIn: [UInt32: String] = [16: "boolean", 17: "bytea", 18: "\"char\"", 19: "name", 20: "bigint", 21: "smallint", 23: "integer", 25: "text", 26: "oid", 114: "json", 142: "xml", 650: "cidr", 700: "real", 701: "double precision", 790: "money", 829: "macaddr", 869: "inet",
    1042: "character", 1043: "character varying", 1082: "date", 1083: "time without time zone", 1114: "timestamp without time zone", 1184: "timestamp with time zone", 1186: "interval", 1266: "time with time zone", 1560: "bit", 1562: "bit varying", 1700: "numeric", 2950: "uuid", 3802: "jsonb", 3614: "tsvector",
    199: "json[]", 1000: "boolean[]", 1005: "smallint[]", 1007: "integer[]", 1009: "text[]", 1015: "character varying[]", 1016: "bigint[]", 1021: "real[]", 1022: "double precision[]", 1041: "inet[]", 1115: "timestamp without time zone[]", 1182: "date[]", 1185: "timestamp with time zone[]", 1231: "numeric[]", 2951: "uuid[]", 3807: "jsonb[]",
    3904: "int4range", 3906: "numrange", 3908: "tsrange", 3910: "tstzrange", 3912: "daterange", 3926: "int8range"]

/// A type in as few letters as people say it.
public func shortType(_ type: String) -> String {
    var t = type
    for (long, short) in [("timestamp with time zone", "timestamptz"), ("timestamp without time zone", "timestamp"), ("time without time zone", "time"), ("time with time zone", "timetz"), ("character varying", "varchar"), ("character", "char"), ("double precision", "double"), ("integer", "int"), ("boolean", "bool")] where t.hasPrefix(long) { t = short + t.dropFirst(long.count); break }
    if t.hasPrefix("timestamp("), let end = t.firstIndex(of: ")") { t = t.contains("with time zone") ? "timestamptz" : "timestamp"; _ = end }
    return t
}

public struct TableName: Hashable, Codable, Sendable { public var schema, name: String; public init(schema: String, name: String) { self.schema = schema; self.name = name } }

/// A table, or something that is read like one.
public struct Relation: Identifiable, Hashable, Codable, Sendable {
    public enum Kind: String, Codable, Sendable { case table = "r", partitioned = "p", view = "v", materialized = "m", foreign = "f" }
    public var id: UInt32
    public var schema, name: String
    public var kind: Kind
    /// About how many there are, as far as the server knows.
    public var rows: Double?
    public var bytes: Double
    /// It is found without the name of its schema.
    public var isVisible: Bool
    public var isReadable: Bool
    public var note: String?

    public init(id: UInt32, schema: String = "public", name: String, kind: Kind = .table, rows: Double? = nil, bytes: Double = 0, isVisible: Bool = true, isReadable: Bool = true, note: String? = nil) {
        self.id = id; self.schema = schema; self.name = name; self.kind = kind; self.rows = rows; self.bytes = bytes; self.isVisible = isVisible; self.isReadable = isReadable; self.note = note
    }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self), count = try c.decodeIfPresent(Double.self, forKey: .rows)
        self.init(id: try c.decode(UInt32.self, forKey: .id), schema: try c.decode(String.self, forKey: .schema), name: try c.decode(String.self, forKey: .name), kind: Kind(rawValue: try c.decode(String.self, forKey: .kind)) ?? .table, rows: count.flatMap { $0 < 0 ? nil : $0 },
                  bytes: try c.decodeIfPresent(Double.self, forKey: .bytes) ?? 0, isVisible: try c.decode(Bool.self, forKey: .isVisible), isReadable: try c.decodeIfPresent(Bool.self, forKey: .isReadable) ?? true, note: try c.decodeIfPresent(String.self, forKey: .note))
    }

    public var tableName: TableName { TableName(schema: schema, name: name) }
    public var sql: String { isVisible ? sqlName(name) : sqlName(schema) + "." + sqlName(name) }
    /// As people say it. With its schema only where the name alone means another one, or none.
    public var label: String { isVisible ? name : schema + "." + name }
    /// It is written with its schema, so that it can't be taken for a table of the same name.
    var exact: Relation { var r = self; r.isVisible = false; return r }
    public var isView: Bool { kind == .view || kind == .materialized }
}

/// What is in a database.
public struct Catalog: Codable, Equatable, Sendable {
    public struct Choice: Codable, Equatable, Sendable { public var id: UInt32, name: String, values: [String] }
    /// As the server counts it: 160004 is 16.4.
    public var version: Int
    public var database = "", user = ""
    public var relations: [Relation]
    public var enums: [Choice] = []
    /// All on this server that can be opened.
    public var databases: [String] = []

    public init(version: Int, database: String = "", user: String = "", relations: [Relation], enums: [Choice] = [], databases: [String] = []) { self.version = version; self.database = database; self.user = user; self.relations = relations; self.enums = enums; self.databases = databases }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(version: try c.decode(Int.self, forKey: .version), database: try c.decodeIfPresent(String.self, forKey: .database) ?? "", user: try c.decodeIfPresent(String.self, forKey: .user) ?? "", relations: try c.decode([Relation].self, forKey: .relations), enums: try c.decodeIfPresent([Choice].self, forKey: .enums) ?? [], databases: try c.decodeIfPresent([String].self, forKey: .databases) ?? [])
    }
    public init(json: String) throws { self = try JSONDecoder().decode(Catalog.self, from: Data(json.utf8)) }

    public subscript(id: UInt32) -> Relation? { relations.first { $0.id == id } }
    public subscript(name: TableName) -> Relation? { relations.first { $0.name == name.name && $0.schema == name.schema } }
    /// As someone would write it: with the schema or without.
    public func find(schema: String?, name: String) -> Relation? { relations.first { r in r.name == name && (schema.map { $0 == r.schema } ?? r.isVisible) } }
    public var versionWords: String { "Postgres \(version / 10000)" + (version % 10000 == 0 ? "" : ".\(version % 10000)") }

    /// Those that someone has made, or that every server has. The rest belongs to the company that runs it.
    private static let open = "datallowconn and not datistemplate and has_database_privilege(datname, 'connect') and datname not in ('azure_maintenance', 'azure_sys', 'rdsadmin', 'cloudsqladmin')"
    /// How large each of them is.
    public static let sizesQuery = "select json_object_agg(datname, pg_database_size(oid)) from pg_database where \(open)"

    /// Takes no locks, so it never waits for a table that is being changed.
    public static let query = """
    select json_build_object('version', current_setting('server_version_num')::int, 'database', current_database(), 'user', current_user,
    'databases', coalesce((select json_agg(datname order by datname) from pg_database where \(open)), '[]'),
    'relations', coalesce((select json_agg(json_build_object('id', c.oid::bigint, 'schema', n.nspname, 'name', c.relname, 'kind', c.relkind,
      'rows', case when c.relkind = 'p' then (select sum(case when x.reltuples > 0 then x.reltuples else pg_stat_get_live_tuples(x.oid) end) from pg_partition_tree(c.oid) t join pg_class x on x.oid = t.relid where t.isleaf) when c.relkind in ('v', 'f') then -1 when c.reltuples > 0 then c.reltuples else pg_stat_get_live_tuples(c.oid) end,
      'bytes', case when c.relkind = 'p' then (select sum(x.relpages::bigint) from pg_partition_tree(c.oid) t join pg_class x on x.oid = t.relid where t.isleaf) else c.relpages::bigint + coalesce((select x.relpages from pg_class x where x.oid = c.reltoastrelid), 0) end * current_setting('block_size')::bigint,
      'isVisible', pg_table_is_visible(c.oid), 'isReadable', has_any_column_privilege(c.oid, 'select'), 'note', obj_description(c.oid, 'pg_class')) order by n.nspname, c.relname)
      from pg_class c join pg_namespace n on n.oid = c.relnamespace
      where c.relkind in ('r', 'p', 'v', 'm', 'f') and not c.relispartition and n.nspname !~ '^pg_' and n.nspname <> 'information_schema' and has_schema_privilege(n.oid, 'usage')), '[]'),
    'enums', coalesce((select json_agg(json_build_object('id', t.oid::bigint, 'name', t.typname, 'values', (select json_agg(e.enumlabel order by e.enumsortorder) from pg_enum e where e.enumtypid = t.oid))) from pg_type t where t.typtype = 'e' and exists (select from pg_enum e where e.enumtypid = t.oid)), '[]'))
    """

    /// The names of all columns, by the table they are in. For suggestions.
    public static let columnsQuery = """
    select json_object_agg(x.id, x.names) from (select a.attrelid::bigint as id, json_agg(a.attname order by a.attnum) as names from pg_attribute a join pg_class c on c.oid = a.attrelid join pg_namespace n on n.oid = c.relnamespace
    where a.attnum > 0 and not a.attisdropped and c.relkind in ('r', 'p', 'v', 'm', 'f') and not c.relispartition and n.nspname !~ '^pg_' and n.nspname <> 'information_schema' group by 1) x
    """
}

public struct Column: Codable, Equatable, Sendable, Identifiable {
    public var number: Int
    public var name, type: String
    public var typeID: UInt32 = 0
    public var kind: ValueKind
    public var isRequired: Bool
    /// What it is when nothing is given.
    public var standard: String?
    /// The server fills it in by itself.
    public var isGenerated = false
    public var note: String?
    /// All values there are, or the usual ones when there are only a few.
    public var values: [String] = []
    public var id: String { name }
    /// The same value is written in another way once someone has set that differently. So it is for anything of which nobody here can say that it isn't.
    public var isDated: Bool { [.moment, .day, .time, .list, .other].contains(type.hasSuffix("[]") ? ValueKind(type: String(type.dropLast(2))) : kind) }

    public init(number: Int, name: String, type: String, kind: ValueKind? = nil, isRequired: Bool = false, standard: String? = nil, values: [String] = []) { self.number = number; self.name = name; self.type = type; self.kind = kind ?? ValueKind(type: type); self.isRequired = isRequired; self.standard = standard; self.values = values }
}

/// Columns that name a row in another table.
public struct Link: Codable, Equatable, Hashable, Sendable {
    public var name: String
    /// Here.
    public var columns: [String]
    public var table: UInt32
    /// There.
    public var target: [String]
    public init(name: String, columns: [String], table: UInt32, target: [String]) { self.name = name; self.columns = columns; self.table = table; self.target = target }
}

public struct Index: Codable, Equatable, Sendable {
    public var name: String
    /// Empty when it is about something worked out from columns.
    public var columns: [String]
    public var isUnique, isPrimary: Bool
    /// It covers only some rows.
    public var isPartial: Bool
    /// Making it has worked. Otherwise it promises nothing.
    public var isValid = true
    public var text: String
    public var bytes: Double
    public init(name: String, columns: [String], isUnique: Bool = false, isPrimary: Bool = false, isPartial: Bool = false, text: String, bytes: Double = 0) { self.name = name; self.columns = columns; self.isUnique = isUnique; self.isPrimary = isPrimary; self.isPartial = isPartial; self.text = text; self.bytes = bytes }
}

/// How a table is built.
public struct TableFacts: Equatable, Sendable {
    public var columns: [Column]
    public var primaryKey: [String]
    public var links: [Link] = []
    /// Where other tables name a row of this one.
    public var references: [Link] = []
    public var indexes: [Index] = []
    public var checks: [String] = []
    /// Something of its own happens when a row is changed here, and that can change the row once more.
    public var hasTriggers = false

    public init(columns: [Column], primaryKey: [String] = [], links: [Link] = [], references: [Link] = [], indexes: [Index] = []) { self.columns = columns; self.primaryKey = primaryKey; self.links = links; self.references = references; self.indexes = indexes }

    private struct Written: Decodable {
        struct C: Decodable { var number: Int, name: String, type: String, typeID: UInt32, isRequired: Bool, standard: String?, identity: String?, generated: String?, note: String?, distinct: Double?, common: [String?]? }
        struct K: Decodable { var kind: String, name: String, columns: [String?]?, table: UInt32?, target: [String?]?, text: String }
        struct R: Decodable { var name: String, table: UInt32, columns: [String], target: [String] }
        struct I: Decodable { var name: String, columns: [String?]?, isUnique: Bool?, isPrimary: Bool?, isPartial: Bool?, isValid: Bool?, text: String, bytes: Double? }
        var columns: [C]?, keys: [K]?, references: [R]?, indexes: [I]?, hasTriggers: Bool?
    }

    public init(json: String, enums: [Catalog.Choice]) throws {
        let w = try JSONDecoder().decode(Written.self, from: Data(json.utf8))
        columns = (w.columns ?? []).map { c in
            let choice = enums.first { $0.id == c.typeID }
            var column = Column(number: c.number, name: c.name, type: c.type, kind: choice != nil ? .choice : ValueKind(type: c.type), isRequired: c.isRequired, standard: c.standard, values: choice?.values ?? (c.common ?? []).compactMap(\.self))
            column.typeID = c.typeID; column.note = c.note; column.isGenerated = c.identity == "a" || c.generated?.isEmpty == false
            return column
        }
        let keys = w.keys ?? []
        primaryKey = keys.first { $0.kind == "p" }?.columns?.compactMap(\.self) ?? []
        links = keys.filter { $0.kind == "f" }.compactMap { k in k.table.map { Link(name: k.name, columns: (k.columns ?? []).compactMap(\.self), table: $0, target: (k.target ?? []).compactMap(\.self)) } }
        references = (w.references ?? []).map { Link(name: $0.name, columns: $0.target, table: $0.table, target: $0.columns) }
        indexes = (w.indexes ?? []).map { i in let names = i.columns ?? []; var index = Index(name: i.name, columns: names.contains { $0 == nil } ? [] : names.compactMap(\.self), isUnique: i.isUnique ?? false, isPrimary: i.isPrimary ?? false, isPartial: i.isPartial ?? false, text: i.text, bytes: i.bytes ?? 0); index.isValid = i.isValid ?? true; return index }
        checks = keys.filter { $0.kind == "c" }.map(\.text); hasTriggers = w.hasTriggers ?? false
    }

    public subscript(name: String) -> Column? { columns.first { $0.name == name } }
    /// Where a value of this column leads. Only when the column is enough to find the row.
    public func link(of column: String) -> Link? { links.first { $0.columns == [column] } }
    public func isIndexed(_ column: String) -> Bool { primaryKey.first == column || indexes.contains { $0.columns.first == column && !$0.isPartial } }
    /// The columns that tell one row from all others.
    public var identity: [String] { !primaryKey.isEmpty ? primaryKey : indexes.first { i in i.isUnique && i.isValid && !i.isPartial && !i.columns.isEmpty && i.columns.allSatisfy { self[$0]?.isRequired == true } }?.columns ?? [] }

    /// The same text can be another row once someone has set differently how that is written.
    public var hasDatedKey: Bool { identity.contains { self[$0]?.isDated == true } }

    public static func query(_ table: UInt32) -> String {
        func names(_ numbers: String, of table: String) -> String { "(select json_agg(a.attname order by k.n) from unnest(\(numbers)) with ordinality k(number, n) left join pg_attribute a on a.attrelid = \(table) and a.attnum = k.number)" }
        return """
        select json_build_object(
        'columns', (select json_agg(json_build_object('number', a.attnum, 'name', a.attname, 'type', format_type(a.atttypid, a.atttypmod), 'typeID', a.atttypid::bigint, 'isRequired', a.attnotnull, 'standard', pg_get_expr(d.adbin, d.adrelid),
          'identity', to_jsonb(a) ->> 'attidentity', 'generated', to_jsonb(a) ->> 'attgenerated', 'note', col_description(a.attrelid, a.attnum), 'distinct', s.n_distinct, 'common', case when s.n_distinct between 1 and 24 then to_json(s.most_common_vals::text::text[]) end) order by a.attnum)
          from pg_attribute a left join pg_attrdef d on d.adrelid = a.attrelid and d.adnum = a.attnum
          left join lateral (select x.n_distinct, x.most_common_vals from pg_stats x join pg_class c on c.oid = a.attrelid join pg_namespace n on n.oid = c.relnamespace where x.schemaname = n.nspname and x.tablename = c.relname and x.attname = a.attname order by x.inherited desc limit 1) s on true
          where a.attrelid = \(table) and a.attnum > 0 and not a.attisdropped),
        'keys', (select json_agg(json_build_object('kind', c.contype, 'name', c.conname, 'columns', \(names("c.conkey", of: "c.conrelid")), 'table', nullif(c.confrelid::bigint, 0), 'target', \(names("c.confkey", of: "c.confrelid")), 'text', pg_get_constraintdef(c.oid)) order by c.contype = 'p' desc, c.conname)
          from pg_constraint c where c.conrelid = \(table) and c.contype in ('p', 'u', 'f', 'c')),
        'references', (select json_agg(json_build_object('name', c.conname, 'table', c.conrelid::bigint, 'columns', \(names("c.conkey", of: "c.conrelid")), 'target', \(names("c.confkey", of: "c.confrelid"))) order by c.conrelid::regclass::text, c.conname)
          from pg_constraint c join pg_class t on t.oid = c.conrelid where c.confrelid = \(table) and c.contype = 'f' and not t.relispartition),
        'indexes', (select json_agg(json_build_object('name', t.relname, 'columns', \(names("(i.indkey::int2[])[0:coalesce((to_jsonb(i) ->> 'indnkeyatts')::int, i.indnatts) - 1]", of: "i.indrelid")), 'isUnique', i.indisunique, 'isPrimary', i.indisprimary, 'isPartial', i.indpred is not null, 'isValid', i.indisvalid, 'text', pg_get_indexdef(i.indexrelid), 'bytes', t.relpages::bigint * current_setting('block_size')::bigint) order by i.indisprimary desc, t.relname)
          from pg_index i join pg_class t on t.oid = i.indexrelid where i.indrelid = \(table)),
        'hasTriggers', exists(select from pg_trigger g where not g.tgisinternal and g.tgenabled <> 'D' and g.tgrelid in (with recursive parts(id) as (select \(table)::oid union all select h.inhrelid from pg_inherits h join parts p on h.inhparent = p.id) select id from parts)) or (select c.relhasrules from pg_class c where c.oid = \(table)))
        """
    }

    // MARK: Writing changes

    /// A value the way it has to be written for this column.
    func written(_ value: String?, for name: String) -> String {
        guard let value else { return "null" }
        switch self[name]?.kind {
        // Without quotes, 0.1 is more exact than such a column can be, and so never the same.
        case .number?: return value.isEmpty ? "null" : isNumber(value) && self[name]?.type != "real" ? value : sqlText(value)
        case .flag?: return ["t", "true"].contains(value.lowercased()) ? "true" : ["f", "false"].contains(value.lowercased()) ? "false" : value.isEmpty ? "null" : sqlText(value)
        case .moment?, .day?, .time?, .uuid?, .json?, .choice?, .list?: return value.isEmpty ? "null" : sqlText(value)
        default: return sqlText(value)
        }
    }

    /// The same for a value that goes into this column. Without quotes, a whole number would be made of 40.5 without a word.
    func stored(_ value: String?, for name: String) -> String {
        guard let value, !value.isEmpty, ["smallint", "integer", "bigint"].contains(self[name]?.type), !value.dropFirst().allSatisfy(\.isNumber) else { return written(value, for: name) }
        return sqlText(value)
    }

    /// The condition that only this row fits. Nil when there is no way to tell.
    public func key(of row: [String: String?]) -> String? {
        let names = identity
        guard !names.isEmpty else { return nil }
        var parts: [String] = []
        for n in names { guard case let value?? = row[n] else { return nil }; parts.append("\(sqlName(n)) = \(written(value, for: n))") }
        return parts.joined(separator: " and ")
    }
    /// The condition that only these rows fit. Nil when there is no way to tell.
    public func keys(of rows: [[String: String?]]) -> String? {
        if rows.count == 1 { return key(of: rows[0]) }
        let names = identity, all = rows.compactMap { row -> String? in
            let values = names.compactMap { n -> String? in if case let value?? = row[n] { written(value, for: n) } else { nil } }
            return values.count < names.count ? nil : values.count == 1 ? values[0] : "(\(values.joined(separator: ", ")))"
        }
        guard !names.isEmpty, !all.isEmpty else { return nil }
        return "\(names.count == 1 ? sqlName(names[0]) : "(\(names.map(sqlName).joined(separator: ", ")))") in (\(all.joined(separator: ", ")))"
    }
    public func delete(_ row: [String: String?], in table: Relation) -> String? { key(of: row).map { "delete from \(table.sql) where \($0)" } }
    public func insert(_ row: [String: String?], in table: Relation, without: Set<String> = []) -> String {
        let names = columns.filter { row.keys.contains($0.name) && !$0.isGenerated && !without.contains($0.name) }.map(\.name)
        guard !names.isEmpty else { return "insert into \(table.sql) default values" }
        return "insert into \(table.sql) (\(names.map(sqlName).joined(separator: ", "))) values (\(names.map { stored(row[$0] ?? nil, for: $0) }.joined(separator: ", ")))"
    }
}

func isNumber(_ s: String) -> Bool {
    var rest = Substring(s); if rest.first == "-" { rest.removeFirst() }
    guard let first = rest.utf8.first, (48...57).contains(first), rest.utf8.allSatisfy({ (48...57).contains($0) || [46, 101, 69, 43, 45].contains($0) }) else { return false }
    return Double(rest) != nil
}
