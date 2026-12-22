# frozen_string_literal: true

module BetterStructureSql
  # Controller for browsing, comparing and downloading stored schema versions
  #
  # Large columns (content, zip_archive) are only read by the actions that
  # need them.
  #
  # @see SchemaVersion
  class SchemaVersionsController < ApplicationController
    # Maximum file size to load into memory (8MB). Larger content is read in
    # slices of this many characters: the database scans the text from its start
    # for every slice, so small ones make a download quadratic (a 50MB version
    # took minutes in 512KB slices)
    MAX_MEMORY_SIZE = 8.megabytes
    # Maximum file size to display in browser (1MB)
    # Large enough for most schemas but keeps browser responsive
    MAX_DISPLAY_SIZE = 1.megabyte
    # Maximum size of the versions one request parses, all together (10MB). The
    # work is linear: per megabyte about 0.2 seconds of CPU when little changed,
    # 1 second when every object did
    MAX_COMPARE_SIZE = 10.megabytes
    # Held while a request parses versions: one at a time per process, so that
    # comparisons cannot take all of its CPU
    PARSING = Mutex.new
    private_constant :PARSING
    # Schema versions listed per page
    PER_PAGE = 100
    # Columns that are cheap to load (everything except content and zip_archive)
    METADATA_COLUMNS = %i[
      id pg_version format_type output_mode created_at
      content_size line_count file_count content_hash
    ].freeze
    # Content type of every schema text response
    TEXT_CONTENT_TYPE = 'text/plain; charset=utf-8'

    # With include_all_helpers off, Rails includes only the helper named like the controller
    helper CompareHelper

    around_action :parse_one_at_a_time, only: %i[compare history]

    # Lists stored schema versions, newest first, one page at a time
    #
    # Loads only metadata (no content or zip_archive) for performance.
    #
    # @return [void]
    # GET /better_structure_sql/schema_versions?page=2
    def index
      @total_count = SchemaVersion.count
      @total_pages = [(@total_count.to_f / PER_PAGE).ceil, 1].max
      @page = requested_page.clamp(1, @total_pages)
      @schema_versions = newest_first.limit(PER_PAGE).offset((@page - 1) * PER_PAGE).load
    end

    # Displays details of a specific schema version
    #
    # Content is loaded for inline display only when it is at most
    # MAX_DISPLAY_SIZE; otherwise +content+ is nil. The ZIP archive is never
    # loaded.
    #
    # @return [void]
    # GET /better_structure_sql/schema_versions/:id
    def show
      @schema_version = SchemaVersion.select(*METADATA_COLUMNS, displayable_content_sql).find(params[:id])
    end

    # Shows what changed between two versions, object by object
    #
    # +to+ defaults to the latest version, and +from+ to the one stored before
    # +to+ in the same format. Versions that cannot be compared leave +@obstacle+,
    # the reason, and their content is not read. The ZIP archives never are.
    # +@damaged_ids+ lists the versions whose content does not match its hash.
    #
    # @return [void]
    # GET /better_structure_sql/schema_versions/compare?from=1&to=2
    def compare
      # Before the latest version: the first one ever may be stored between the two queries
      @from = find_requested(:from) if params[:from].present?
      @to = params[:to].present? ? find_requested(:to) : (newest_first.first || @from)
      @from ||= stored_before(@to)
      @obstacle = comparison_obstacle
      return if @obstacle

      old_content, new_content = contents_of(@from, @to)
      @damaged_ids = { @from => old_content, @to => new_content }.filter_map do |version, content|
        version.id unless version.hash_matches?(SchemaVersions.calculate_hash(content))
      end
      @identical = old_content == new_content
      @changes = @identical ? [] : changes_between(old_content, new_content)
    end

    # Shows in which stored versions one object was added, changed or removed
    #
    # Searches the newest SQL versions: at most PER_PAGE, and no more than fit
    # into MAX_COMPARE_SIZE together. One that is larger on its own is skipped.
    #
    # @return [void]
    # GET /better_structure_sql/schema_versions/history?object_type=table&name=users
    def history
      @name = params.require(:name).to_s
      @object_type = params[:object_type].presence&.to_s
      sql_versions = SchemaVersion.by_format('sql')
      small_versions = sql_versions.where(content_size: ..MAX_COMPARE_SIZE)
      @total_count = small_versions.count
      @too_large_count = sql_versions.count - @total_count
      searched_ids = ids_within_compare_size(small_versions.latest_first.limit(PER_PAGE).pluck(:id, :content_size))
      @searched_count = searched_ids.size
      @history = SchemaHistory.new(@name, object_type: @object_type, connection: BetterStructureSql.connection(SchemaVersion),
                                          versions: SchemaVersion.where(id: searched_ids))
    end

    # Downloads raw content of a schema version as plain text
    #
    # @return [void]
    # GET /better_structure_sql/schema_versions/:id/raw
    def raw
      version = find_metadata
      send_content(version, "schema_version_#{version.id}_#{file_extension(version)}.txt")
    end

    # Downloads schema version in appropriate format
    #
    # Multi-file versions with ZIP archives are sent as .zip files.
    # Single-file versions are sent as .sql or .rb files.
    #
    # @return [void]
    # GET /better_structure_sql/schema_versions/:id/download
    def download
      version = find_metadata
      zip_archive = SchemaVersion.where(id: version.id).pick(:zip_archive) if version.multi_file?

      if zip_archive.present?
        send_zip_download(version, zip_archive)
      else
        send_content(version, "schema_version_#{version.id}.#{file_extension(version)}")
      end
    end

    private

    def parse_one_at_a_time
      return render_busy unless PARSING.try_lock

      begin
        yield
      ensure
        PARSING.unlock
      end
    end

    def render_busy
      render plain: 'Another comparison is running. Try again in a moment.', status: :too_many_requests
    end

    def requested_page
      Integer(params[:page].to_s, 10)
    rescue ArgumentError
      1
    end

    def newest_first
      SchemaVersion.select(*METADATA_COLUMNS).order(created_at: :desc, id: :desc)
    end

    # The version a query parameter names. Ids are numeric, as in the routes
    def find_requested(parameter)
      id = params[parameter].to_s
      raise ActiveRecord::RecordNotFound unless id.match?(/\A\d+\z/)

      find_metadata(id)
    end

    def stored_before(version)
      return if version.nil?

      newest_first.where(format_type: version.format_type)
                  .where('created_at < :time OR (created_at = :time AND id < :id)', time: version.created_at, id: version.id)
                  .first
    end

    def ids_within_compare_size(ids_and_sizes)
      total = 0
      ids_and_sizes.take_while { |_, size| (total += size) <= MAX_COMPARE_SIZE }.map(&:first)
    end

    def comparison_obstacle
      if @from.nil?
        'There is no earlier version to compare with. A version is stored each time the schema changes.'
      elsif @from.format_type != @to.format_type
        'A Ruby schema and an SQL schema cannot be compared.'
      elsif @from.content_size + @to.content_size > MAX_COMPARE_SIZE
        "These versions are too large to compare here (limit: #{MAX_COMPARE_SIZE / 1.megabyte} MB together). " \
          'Download both and compare the files.'
      end
    end

    def contents_of(*versions)
      contents = SchemaVersion.where(id: versions.map(&:id)).pluck(:id, :content).to_h
      versions.map do |version|
        contents.fetch(version.id) { raise ActiveRecord::RecordNotFound } # deleted by retention meanwhile
      end
    end

    def changes_between(old_content, new_content)
      return [whole_file_change(old_content, new_content)] if @to.format_type == 'rb'

      SchemaDiff.new(old_content, new_content, dialect:).changes
    end

    # Only SQL is compared object by object: a Ruby schema is one object
    def whole_file_change(old_content, new_content)
      SchemaDiff::Change.new(action: :changed, object_type: 'file', name: 'schema.rb', old_sql: old_content, new_sql: new_content, dialect:)
    end

    def dialect
      Adapters::Registry.adapter_for(BetterStructureSql.connection(SchemaVersion), adapter_override: BetterStructureSql.configuration.adapter).dialect
    end

    # Selects content only when small enough to display, in a single query
    def displayable_content_sql
      Arel.sql("CASE WHEN content_size <= #{MAX_DISPLAY_SIZE.to_i} THEN content END AS content")
    end

    def find_metadata(id = params[:id])
      SchemaVersion.select(*METADATA_COLUMNS).find(id)
    end

    # Maps the stored format to a known extension so the stored value never
    # reaches a response header
    def file_extension(version)
      version.format_type == 'rb' ? 'rb' : 'sql'
    end

    # Sends the validated ZIP archive of a multi-file schema version
    def send_zip_download(version, zip_archive)
      BetterStructureSql::ZipGenerator.validate_zip!(zip_archive)

      send_data zip_archive,
                filename: "schema_version_#{version.id}_#{version.created_at.to_i}.zip",
                type: 'application/zip',
                disposition: 'attachment'
    rescue Zip::Error, BetterStructureSql::ZipGenerator::ZipError => e
      logger&.error("[BetterStructureSql] Invalid ZIP archive for schema version #{version.id}: #{e.message}")
      render plain: 'Stored ZIP archive is invalid', status: :internal_server_error
    end

    # Sends content as a text attachment, streaming it when larger than MAX_MEMORY_SIZE
    def send_content(version, filename)
      return stream_content(version, filename) if version.content_size > MAX_MEMORY_SIZE

      send_data contents_of(version).first, filename:, type: TEXT_CONTENT_TYPE, disposition: 'attachment'
    end

    def stream_content(version, filename)
      # Read before the status is sent, so that a version deleted meanwhile is a 404
      first_slice = content_slice(version.id, 1) or raise ActiveRecord::RecordNotFound

      response.headers['Content-Type'] = TEXT_CONTENT_TYPE
      response.headers['Content-Disposition'] =
        ActionDispatch::Http::ContentDisposition.format(disposition: 'attachment', filename:)
      response.headers['X-Accel-Buffering'] = 'no' # Disable proxy buffering
      # Rack::ETag reads a whole body to compute the ETag, unless the response has this
      response.last_modified = version.created_at

      self.response_body = content_chunks(version, first_slice)
    end

    # Reads content from the database one slice at a time, so a large schema
    # is never held in memory as a whole
    def content_chunks(version, chunk)
      Enumerator.new do |yielder|
        position = 1
        bytes_left = version.content_size
        until chunk.to_s.empty?
          yielder << chunk
          # The last one is shorter. In bytes: a PostgreSQL database with SQL_ASCII counts those
          break if chunk.bytesize < MAX_MEMORY_SIZE

          bytes_left -= chunk.bytesize
          position += MAX_MEMORY_SIZE
          chunk = content_slice(version.id, position)
          # Deleted by retention meanwhile: a broken download, not a short file
          raise ActiveRecord::RecordNotFound if chunk.nil? && bytes_left.positive?
        end
      end
    end

    # Rails caches the results of a request's queries until it ends, every slice with them
    def content_slice(version_id, position)
      SchemaVersion.uncached do
        slice = SchemaVersion.where(id: version_id)
                             .pick(Arel.sql("SUBSTR(content, #{position.to_i}, #{MAX_MEMORY_SIZE.to_i})"))
        SchemaVersion.type_for_attribute('content').deserialize(slice)
      end
    end
  end
end
