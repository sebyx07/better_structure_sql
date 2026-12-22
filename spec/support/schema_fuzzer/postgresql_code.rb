# frozen_string_literal: true

require_relative 'model'
require_relative 'postgresql_types'

module SchemaFuzzer
  # Functions, triggers, views, rules, policies and comments
  module PostgresqlCode
    include PostgresqlTypes

    PLPGSQL_NOISE = [
      "  -- it's a comment; with $$ and \"quotes\"\n", "  /* nested /* comment */ ; */\n", "\n\n\n", "  PERFORM 1;   \n", "\t\n", "  RAISE NOTICE '%; %%', E'a\\\\b';\n",
      "  IF true THEN\n    NULL;\n  END IF;\n", "  EXECUTE $q$SELECT '-- Tables'$q$;\n", "-- Tables\n", "  PERFORM 'multi\n\n\nline   \n';\n", "  -- windows\r\n",
      "  PERFORM '\\', ''';''';\n"
    ].freeze
    SQL_NOISE = ['/* ; */ ', "-- it's $$\n", "\n\n\n", "SELECT 'a;b';\n", "   \n", "-- Functions\n", "\t"].freeze
    FUNCTION_OPTIONS = [
      'STRICT', 'SECURITY DEFINER', 'PARALLEL SAFE', 'PARALLEL RESTRICTED', 'COST 5', 'LEAKPROOF', 'SET search_path TO pg_catalog, public', "SET work_mem = '8MB'",
      "SET \"app.Some_Name\" = 'x, ''y'''", "SET search_path TO ''", 'SET DateStyle TO iso, dmy'
    ].freeze
    # Families with an ordering every query below may use
    SORTABLE = %i[text number uuid date].freeze

    private

    # --- functions -----------------------------------------------------------------

    # Functions that need no relation: usable in defaults, checks and indexes
    def function
      send(dice.pick(%i[immutable_function immutable_function immutable_function constant_function constant_function standard_body_function procedure type_function]),
           overloaded_name)
    end

    # Sometimes the name of an existing function. Not of one that indexes, defaults or views call: a second
    # candidate for that call would make it ambiguous when they are created again
    def overloaded_name
      routine = dice.pick(@routines.reject { |candidate| candidate.kind == :immutable || candidate.call }) if dice.chance(15)
      routine ? routine.name : dice.name(:routine)
    end

    def immutable_function(name)
      constant = dice.pick(@routines.select { |routine| routine.kind == :number })
      arguments = dice.pick(['integer', 'a integer', "a integer, b integer DEFAULT #{constant ? constant.call : 6}", 'a integer, b integer DEFAULT 5', "a integer, b text DEFAULT #{literal(dice.text)}", 'IN a integer, VARIADIC rest text[]'])
      created = create_function("#{quote(name)}(#{arguments}) RETURNS integer", "IMMUTABLE LANGUAGE sql#{function_options}", sql_body('$1 + 1'))
      register_routine(name, arguments, :immutable) if created
    end

    # Takes no arguments, so a column default can call it
    def constant_function(name)
      returns, family, value = dice.pick([['text', :text, literal(dice.text)], ['integer', :number, '7'], ['uuid', :uuid, 'gen_random_uuid()'], ['jsonb', :jsonb, "'{}'::jsonb"], ['text[]', :text_array, "ARRAY['a', 'b']"]])
      options = "#{dice.pick(%w[VOLATILE STABLE])} LANGUAGE plpgsql#{function_options}"
      created = create_function("#{quote(name)}() RETURNS #{returns}", options, plpgsql_body("RETURN #{value};"))
      register_routine(name, '', family, "#{qualified(name)}()") if created
    end

    def create_function(signature, options, body)
      add("CREATE FUNCTION #{signature} #{options} AS #{dice.chance(25) ? plain_literal(body) : dollar_quote(body)}")
    end

    def register_routine(name, arguments, kind, call = nil)
      @routines << Routine.new(name, kind, call)
      signature = arguments.gsub(/ DEFAULT .*/m, '')
      commentable('ROUTINE', "#{qualified(name)}(#{signature})")
    end

    def function_options
      dice.some(FUNCTION_OPTIONS, 0, 2).map { |option| " #{option}" }.join
    end

    def sql_body(expression) = "#{dice.some(SQL_NOISE, 0, 3).join}SELECT #{expression}#{dice.pick(['', ';', " ;\n", "\n", ' -- end', "\n\n\n"])}"

    def plpgsql_body(final)
      declare = "\nDECLARE\n  \"my var\" text := 'x;\n\n\ny';\n" if dice.chance(30)
      "#{declare}BEGIN\n#{dice.some(PLPGSQL_NOISE, 0, 4).join}  #{final}\nEND#{dice.pick(['', ';', ";\n", " ;  \n\n"])}"
    end

    # SQL-standard bodies are stored parsed and deparsed by the server
    def standard_body_function(name)
      body = dice.pick(['RETURN a + 1', "BEGIN ATOMIC\n SELECT 1;\n SELECT a + 2;\nEND", "RETURN CASE WHEN a > 1 THEN 'it''s;'::text ELSE '\n\n\n'::text END::text = 'x'"])
      returns = body.include?('CASE') ? 'boolean' : 'integer'
      return unless add("CREATE FUNCTION #{quote(name)}(a integer) RETURNS #{returns} IMMUTABLE LANGUAGE sql#{function_options} #{body}")

      register_routine(name, 'a integer', returns == 'integer' ? :immutable : :boolean)
    end

    def procedure(name)
      arguments = dice.pick(['', 'a integer', 'INOUT a integer', "a text DEFAULT 'x, y'"])
      return unless add("CREATE PROCEDURE #{quote(name)}(#{arguments}) LANGUAGE plpgsql AS #{dollar_quote(plpgsql_body('NULL;'))}")

      register_routine(name, arguments, :procedure)
    end

    # Takes or returns a custom type
    def type_function(name)
      type = dice.pick(@types)
      return unless type

      argument = "a #{qualified(type.name)}#{'[]' if dice.chance(20)}"
      options = "#{dice.pick(%w[IMMUTABLE STABLE])} LANGUAGE sql#{function_options}"
      created = create_function("#{quote(name)}(#{argument}) RETURNS boolean", options, sql_body('$1 IS NOT NULL'))
      register_routine(name, argument, :type_check) if created
    end

    # Functions that read relations; views may read them in turn
    def relation_function
      relation = dice.pick(relations(:table, :view, :matview, :partitioned))
      return unless relation

      name = dice.name(:routine)
      from = quote(relation.name)
      case dice.between(1, 5)
      when 1 then setof_function(name)
      when 2..3 then counting_function(name, counted(from))
      when 4
        created = create_function("#{quote(name)}(r public.#{from}) RETURNS text", 'IMMUTABLE LANGUAGE sql', sql_body("'x'::text"))
        register_routine(name, "r public.#{from}", :row) if created
        @row_readers << [name, relation] if created
      else
        body = plpgsql_body("RETURN QUERY SELECT 1, 'x'::text;")
        created = create_function("#{quote(name)}() RETURNS TABLE(\"out a\" integer, b text)", 'LANGUAGE plpgsql ROWS 10', body)
        register_routine(name, '', :table) if created
      end
    end

    # What a function counts: a relation, or the result of another function that reads one. Mostly with
    # its schema: PostgreSQL 17 and later fill a materialized view without public in the search_path
    def counted(from)
      reader = dice.pick(@routines.select { |routine| routine.kind == :count }) if dice.chance(25)
      return "(SELECT #{reader.call}) AS counted" if reader

      dice.chance(80) ? "public.#{from}" : from
    end

    def setof_function(name)
      # Not of a child: it gets a column whenever its parent does, see @row_types
      relation = dice.pick(relations(:table, :view, :matview, :partitioned).reject { |candidate| @parents.key?(candidate) })
      return unless relation

      from = quote(relation.name)
      return unless create_function("#{quote(name)}() RETURNS SETOF public.#{from}", 'STABLE LANGUAGE sql', "SELECT * FROM public.#{from}")

      register_routine(name, '', :setof)
      @row_types << relation
      @relations << Relation.new(name, :setof, relation.columns.map(&:dup), [])
    end

    # With a text body, or a parsed one whose dependencies the server tracks
    def counting_function(name, from)
      signature = "#{quote(name)}() RETURNS bigint"
      parsed = dice.chance(50)
      created = add("CREATE FUNCTION #{signature} STABLE LANGUAGE sql BEGIN ATOMIC\n SELECT count(*) FROM #{from};\nEND") if parsed
      created = create_function(signature, 'STABLE LANGUAGE sql', sql_body("count(*) FROM #{from}")) unless parsed
      register_routine(name, '', :count, "#{qualified(name)}()") if created
    end

    def aggregate
      name = dice.name(:routine)
      state = dice.chance(50) ? state_function : 'int4pl'
      options = dice.pick(["SFUNC = #{state}, STYPE = integer, INITCOND = '0'", "SFUNC = #{state}, STYPE = integer, PARALLEL = safe", 'SFUNC = int4larger, STYPE = integer, SORTOP = >'])
      return unless add("CREATE AGGREGATE #{quote(name)}(integer) (#{options})")

      @aggregates << name
      commentable('AGGREGATE', "#{qualified(name)}(integer)")
    end

    def state_function
      name = dice.name(:routine)
      create_function("#{quote(name)}(integer, integer) RETURNS integer", 'IMMUTABLE LANGUAGE sql', 'SELECT $1 + $2') ? qualified(name) : 'int4pl'
    end

    # --- triggers, rules and policies -------------------------------------------------

    def trigger_function
      name = dice.name(:routine)
      final = dice.pick(['RETURN NEW;', 'RETURN NULL;', "NEW := NEW;\n\n\n  RETURN NEW;"])
      return unless create_function("#{quote(name)}() RETURNS trigger", "LANGUAGE plpgsql#{function_options}", plpgsql_body(final))

      @trigger_functions << name
      commentable('FUNCTION', "#{qualified(name)}()")
    end

    def trigger
      trigger_function if @trigger_functions.empty?
      relation = dice.pick(relations(:table, :table, :partitioned, :partition, :view))
      function = dice.pick(@trigger_functions)
      return unless relation && function

      name = dice.name([relation.name, :trigger])
      events = trigger_events(relation)
      arguments = Array.new(dice.between(0, 2)) { plain_literal(dice.text) }.join(', ')
      return unless add("CREATE #{trigger_head(name, relation, events)} EXECUTE FUNCTION #{qualified(function)}(#{arguments})")

      commentable('TRIGGER', "#{quote(name)} ON #{quote(relation.name)}")
      return unless relation.kind != :view && dice.chance(20)

      add("ALTER TABLE #{quote(relation.name)} #{dice.pick(['DISABLE', 'ENABLE ALWAYS', 'ENABLE REPLICA'])} TRIGGER #{quote(name)}")
    end

    def trigger_events(relation)
      column = dice.pick(relation.columns)
      events = dice.some(%w[INSERT DELETE UPDATE], 1, 3)
      events.map { |event| event == 'UPDATE' && column && dice.chance(40) ? "UPDATE OF #{quote(column.name)}" : event }.join(' OR ')
    end

    def trigger_head(name, relation, events)
      target = "ON #{quote(relation.name)}"
      return "TRIGGER #{quote(name)} INSTEAD OF #{events.gsub(/ OF .*?(?= OR |\z)/m, '')} #{target} FOR EACH ROW" if relation.kind == :view

      case dice.between(1, 10)
      when 1..2
        "CONSTRAINT TRIGGER #{quote(name)} AFTER #{events} #{target} DEFERRABLE#{' INITIALLY DEFERRED' if dice.chance(50)} FOR EACH ROW"
      when 3..4 then "TRIGGER #{quote(name)} AFTER INSERT #{target} REFERENCING NEW TABLE AS \"new rows\" FOR EACH STATEMENT"
      when 5..6 then "TRIGGER #{quote(name)} #{dice.pick(%w[BEFORE AFTER])} #{events} #{target} FOR EACH STATEMENT"
      else "TRIGGER #{quote(name)} #{dice.pick(%w[BEFORE AFTER])} #{events} #{target} FOR EACH ROW#{trigger_condition(relation, events)}"
      end
    end

    def trigger_condition(relation, events)
      column = dice.pick(relation.columns.reject(&:generated))
      return unless column && dice.chance(50)
      return " WHEN (NEW.#{quote(column.name)} IS NOT NULL)" unless events.include?('DELETE')

      ' WHEN (pg_trigger_depth() = 0)'
    end

    def rule
      relation = dice.pick(relations(:table, :view))
      return unless relation

      name = dice.name([relation.name, :rule])
      command = dice.pick([
        'DO ALSO NOTHING', 'DO INSTEAD NOTHING', "DO ALSO SELECT 'it''s; -- x'::text", "DO ALSO (SELECT 1; SELECT 'a\n\n\nb')",
        'DO ALSO NOTIFY "my channel"'
      ])
      return unless add("CREATE RULE #{quote(name)} AS ON #{dice.pick(%w[INSERT UPDATE DELETE])} TO #{quote(relation.name)} #{command}")

      commentable('RULE', "#{quote(name)} ON #{quote(relation.name)}")
    end

    def policy
      relation = dice.pick(relations(:table, :partitioned))
      add("ALTER TABLE #{quote(relation.name)} #{dice.pick(%w[ENABLE ENABLE FORCE])} ROW LEVEL SECURITY")
      check = relation_predicate(relation)
      return unless check

      name = dice.name([relation.name, :policy])
      command, clauses = dice.pick([
        ['ALL', "USING (#{check})"], ['SELECT', "USING (#{check})"], ['INSERT', "WITH CHECK (#{check})"], ['UPDATE', "USING (true) WITH CHECK (#{check})"],
        ['DELETE', "USING (EXISTS (SELECT 1 FROM #{quote(relation.name)} x WHERE #{check.gsub(quote(relation.name), 'x')}))"]
      ])
      return unless add("CREATE POLICY #{quote(name)} ON #{quote(relation.name)}#{' AS RESTRICTIVE' if dice.chance(30)} FOR #{command} " \
                        "TO #{dice.pick(['PUBLIC', 'PUBLIC', 'CURRENT_USER', 'pg_read_all_data, pg_monitor'])} #{clauses}")

      commentable('POLICY', "#{quote(name)} ON #{quote(relation.name)}")
    end

    # --- views ------------------------------------------------------------------------

    def view
      name = dice.name(:relation)
      query, columns = view_query(name)
      return unless query

      options = dice.pick(['', '', '', '', ' WITH (security_barrier = true)', since?(15) ? ' WITH (security_invoker = true)' : ''])
      ending = dice.pick(['', ';', "\n", '', '', '', "\nWITH CHECK OPTION", ' WITH LOCAL CHECK OPTION'])
      ending = '' if ending.include?('CHECK') && !query.match?(/\ASELECT "(?!.*(?:JOIN|GROUP|LIMIT|\(\)))/m)
      return unless add("CREATE VIEW #{quote(name)}#{options} AS #{query}#{ending}")

      relation = register(name, :view, columns)
      column = dice.pick(columns)
      add("ALTER VIEW #{quote(name)} ALTER COLUMN #{quote(column.name)} SET DEFAULT #{default_for(column.family)}") if relation && column && dice.chance(8)
    end

    def materialized_view
      name = dice.name(:relation)
      query, columns = view_query(name)
      return unless query

      options = ' WITH (fillfactor = 70)' if dice.chance(15)
      register(name, :matview, columns) if add("CREATE MATERIALIZED VIEW #{quote(name)}#{options} AS #{query}#{dice.pick(['', ' WITH NO DATA', ' WITH DATA'])}")
    end

    # @return [Array(String, Array<Column>), nil] Query and the columns it returns
    def view_query(scope)
      source = dice.pick(relations(:table, :table, :partitioned, :view, :matview, :setof))
      return if source.nil? || source.columns.empty?

      from = source.kind == :setof ? "#{qualified(source.name)}()" : quote(source.name)
      condition = relation_predicate(source) if dice.chance(50)
      where = condition ? " WHERE #{condition}" : ''
      case dice.between(1, 10)
      when 1..4 then projection(scope, source, from, where)
      when 5 then ["SELECT * FROM #{from}#{where}", source.columns.map { |column| Column.new(column.name, column.type, column.family) }]
      when 6 then joined_query(scope, source, from)
      when 7 then common_table_query(scope, from, where)
      when 8 then aggregate_query(scope, source, from, where)
      when 9 then call_query(scope)
      else union_query(scope)
      end
    end

    def projection(scope, source, from, where)
      columns = []
      parts = dice.some(source.columns, 1, 4).map do |column|
        name = dice.chance(50) ? column.name : dice.name(scope)
        next if columns.any? { |other| other.name == name }

        columns << Column.new(name, column.type, column.family)
        "#{quote(column.name)} AS #{quote(name)}"
      end
      expression = relation_expression(source)
      if expression && dice.chance(60)
        columns << Column.new(dice.name(scope), 'text', :text)
        parts << "(#{expression})::text AS #{quote(columns.last.name)}"
      end
      order = " ORDER BY 1#{' DESC NULLS LAST' if dice.chance(50)} LIMIT 10 OFFSET 1" if columns.first.family == :text && dice.chance(20)
      ["SELECT #{'DISTINCT ' if columns.all? { |column| SORTABLE.include?(column.family) } && dice.chance(10)}#{parts.compact.join(', ')} FROM #{from}#{where}#{order}", columns]
    end

    def joined_query(scope, source, from)
      other = dice.pick(relations(:table, :view, :matview))
      left = dice.pick(source.columns)
      right = dice.pick(other.columns) if other
      return unless right

      columns = [Column.new(dice.name(scope), left.type, left.family), Column.new(dice.name(scope), right.type, right.family)]
      join = dice.pick(['CROSS JOIN %s b', 'LEFT JOIN %s b ON true', 'JOIN LATERAL (SELECT * FROM %s LIMIT 1) b ON 1 = 1'])
      ["SELECT a.#{quote(left.name)} AS #{quote(columns.first.name)}, b.#{quote(right.name)} AS #{quote(columns.last.name)} FROM #{from} a #{join.sub('%s') { quote(other.name) }}", columns]
    end

    def common_table_query(scope, from, where)
      columns = [Column.new(dice.name(scope), 'bigint', :number)]
      name = quote(columns.first.name)
      dice.pick([
        "WITH q AS (SELECT count(*) AS n FROM #{from}#{where}) SELECT n AS #{name} FROM q",
        "WITH RECURSIVE \"r s\"(n) AS (SELECT 1::bigint UNION ALL SELECT n + 1 FROM \"r s\" WHERE n < 5) SELECT n AS #{name} FROM \"r s\"",
        "WITH q AS MATERIALIZED (SELECT 1 FROM #{from}) SELECT row_number() OVER (ORDER BY 1 DESC) AS #{name} FROM q",
        "SELECT count(*) FILTER (WHERE true) AS #{name} FROM #{from}#{where}",
        "SELECT n AS #{name} FROM generate_series(1::bigint, 3) WITH ORDINALITY AS s(n, \"o'\")"
      ]).then { |query| [query, columns] }
    end

    def aggregate_query(scope, source, from, where)
      key = dice.pick(source.columns.select { |column| SORTABLE.include?(column.family) })
      return unless key

      columns = [Column.new(key.name, key.type, key.family), Column.new(dice.name(scope), 'text', :text)]
      quoted = quote(key.name)
      own = dice.pick(@aggregates)
      return ["SELECT #{quoted}, #{qualified(own)}(1)::text AS #{quote(columns.last.name)} FROM #{from}#{where} GROUP BY 1", columns] if own && dice.chance(50)

      [
        "SELECT #{quoted}, string_agg(#{quoted}::text, #{literal(dice.text)} ORDER BY #{quoted} DESC) AS #{quote(columns.last.name)} FROM #{from}#{where} " \
        "GROUP BY #{dice.pick([quoted, "ROLLUP(#{quoted})"])} HAVING count(*) > 1", columns
      ]
    end

    def call_query(scope)
      routine = dice.pick(@routines.select(&:call))
      return unless routine

      columns = [Column.new(dice.name(scope), 'text', :text)]
      ["SELECT (#{routine.call})::text AS #{quote(columns.first.name)}", columns]
    end

    def union_query(scope)
      columns = [Column.new(dice.name(scope), 'text', :text), Column.new(dice.name(scope), 'integer', :number)]
      names = columns.map { |column| quote(column.name) }
      ["SELECT #{literal(dice.text)}::text AS #{names.first}, 1 AS #{names.last} #{dice.pick(['UNION ALL', 'UNION', 'EXCEPT'])} SELECT #{literal(dice.text)}, -2", columns]
    end

    # --- comments ---------------------------------------------------------------------

    def comment
      target = dice.pick(@comment_targets)
      add("COMMENT ON #{target} IS #{literal(dice.text)}") if target
    end
  end
end
