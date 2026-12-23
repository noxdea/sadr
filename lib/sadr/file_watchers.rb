# frozen_string_literal: true

module Sadr
  module FileWatchers
    MAX_EXPANSIONS = 10_000
    FLAGS = File::FNM_PATHNAME | File::FNM_EXTGLOB | File::FNM_DOTMATCH

    module_function

    def valid?(options)
      watchers = options["watchers"] if options.is_a?(Hash)
      return false unless watchers.is_a?(Array) && watchers.length <= MAX_EXPANSIONS

      total = watchers.sum do |watcher|
        return false unless watcher.is_a?(Hash) && (watcher["kind"].nil? || Protocol.uint?(watcher["kind"]))

        base, pattern = split(watcher["globPattern"], "/")
        return false unless base && pattern.bytesize <= 8192 && !pattern.include?("\0")

        expansions(pattern)
      end
      total <= MAX_EXPANSIONS
    rescue Error
      false
    end

    def match?(options, path, type, root)
      options["watchers"].any? do |watcher|
        next false if ((watcher["kind"] || 7) & (1 << (type - 1))).zero?

        base, pattern = split(watcher["globPattern"], root)
        next File.fnmatch?(tail(pattern), path, FLAGS) if File.absolute_path?(pattern)

        relative = path.delete_prefix("#{base.chomp("/")}/")
        relative != path && File.fnmatch?(tail(pattern), relative, FLAGS)
      end
    end

    # File operation filters match whole paths. Servers send them unchecked, so ill-formed or costly ones match nothing.
    def operation?(options, path, folder)
      filters = options["filters"] if options.is_a?(Hash)
      return false unless filters.is_a?(Array) && filters.length <= MAX_EXPANSIONS

      patterns = filters.filter_map do |filter|
        next unless filter.is_a?(Hash) && [nil, "file"].include?(filter["scheme"]) && filter["pattern"].is_a?(Hash)

        glob, matches, extra = filter["pattern"].values_at("glob", "matches", "options")
        next unless glob.is_a?(String) && glob.bytesize <= 8192 && !glob.include?("\0")
        next if matches && matches != (folder ? "folder" : "file")

        [glob, extra.is_a?(Hash) && extra["ignoreCase"] ? FLAGS | File::FNM_CASEFOLD : FLAGS]
      end
      return false if patterns.sum { |glob, _| expansions(glob) } > MAX_EXPANSIONS

      patterns.any? { |glob, flags| File.fnmatch?(tail(glob), path, flags) }
    end

    def split(glob, root)
      return [root, glob] if glob.is_a?(String)
      return unless glob.is_a?(Hash) && glob["pattern"].is_a?(String)

      base = glob["baseUri"]
      base = base["uri"] if base.is_a?(Hash)
      [Protocol.path(base), glob["pattern"]] if base.is_a?(String)
    end

    # File.fnmatch only recurses for "**/"; LSP lets "**" end a pattern.
    def tail(pattern) = pattern.gsub(/\*\*(?=\z|[,}])/, "**/*")

    # Brace groups multiply when File.fnmatch expands them; this bounds the product from above.
    def expansions(pattern)
      groups = pattern.count("{")
      groups.zero? ? 1 : (pattern.count(",") + groups).fdiv(groups)**groups
    end

    private_class_method :split, :tail, :expansions
  end
  private_constant :FileWatchers
end
