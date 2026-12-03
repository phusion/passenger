#  Phusion Passenger - https://www.phusionpassenger.com/
#  Copyright (c) 2014-2026 Asynchronous B.V.
#
#  "Passenger", "Phusion Passenger" and "Union Station" are registered
#  trademarks of Asynchronous B.V.
#
#  Permission is hereby granted, free of charge, to any person obtaining a copy
#  of this software and associated documentation files (the "Software"), to deal
#  in the Software without restriction, including without limitation the rights
#  to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
#  copies of the Software, and to permit persons to whom the Software is
#  furnished to do so, subject to the following conditions:
#
#  The above copyright notice and this permission notice shall be included in
#  all copies or substantial portions of the Software.
#
#  THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
#  IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
#  FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
#  AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
#  LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
#  OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
#  THE SOFTWARE.

require 'etc'
PhusionPassenger.require_passenger_lib 'ruby_core_enhancements'
PhusionPassenger.require_passenger_lib 'standalone/config_options_list'

module PhusionPassenger

  module Standalone

    module ConfigUtils

      extend self    # Make methods available as class methods.

      def self.included(klass)
        # When included into another class, make sure that Utils
        # methods are made private.
        public_instance_methods(false).each do |method_name|
          klass.send(:private, method_name)
        end
      end

      class ConfigLoadError < StandardError
      end

      def global_config_file_path
        @global_config_file_path ||= File.join(PhusionPassenger.home_dir,
          USER_NAMESPACE_DIRNAME, "standalone", "config.json")
      end

      def load_local_config_file_from_app_dir_param!(argv)
        if argv.empty?
          app_dir = Dir.logical_pwd
        elsif argv.size == 1
          app_dir = argv[0]
        end
        local_options = {}
        if app_dir
          begin
            ConfigUtils.load_local_config_file!(app_dir, local_options)
          rescue ConfigUtils::ConfigLoadError => e
            abort "*** ERROR: #{e.message}"
          end
        end
        local_options
      end

      def load_local_config_file!(app_dir, options)
        config_file = File.join(app_dir, "Passengerfile.json")
        if !File.exist?(config_file)
          config_file = File.join(app_dir, "passenger-standalone.json")
        end
        if File.exist?(config_file)
          local_options = load_config_file(config_file, require_root_controlled: true)
          options.merge!(local_options)
        end
      end

      # `require_root_controlled` is for config files in the app directory,
      # which the app's user may control: see `check_root_controlled_config_file!`.
      def load_config_file(filename, require_root_controlled: false)
        if !defined?(PhusionPassenger::Utils::JSON)
          PhusionPassenger.require_passenger_lib 'utils/json'
        end
        begin
          data = File.open(filename, "r:utf-8") do |f|
            check_root_controlled_config_file!(filename, f.stat) if require_root_controlled
            f.read
          end
        rescue SystemCallError => e
          raise ConfigLoadError, "cannot load config file #{filename} (#{e})"
        end

        begin
          config = PhusionPassenger::Utils::JSON.parse(data)
        rescue FrozenError => e
          raise ConfigLoadError, "cannot parse config file #{filename} (#{e}): #{e.backtrace.join("\n")}"
        rescue => e
          raise ConfigLoadError, "cannot parse config file #{filename} (#{e})"
        end
        if !config.is_a?(Hash)
          raise ConfigLoadError, "cannot parse config file #{filename} (it does not contain an object)"
        end

        result = {}
        config_file_dir = File.dirname(File.absolute_logical_path(filename))
        config.each_pair do |key, val|
          key = key.to_sym
          spec_item = CONFIG_NAME_INDEX[key]
          if spec_item
            begin
              result[key] = parse_config_value(spec_item, val, config_file_dir)
            rescue ConfigLoadError => e
              raise ConfigLoadError, "cannot parse config file #{filename} " \
                "(error in config option '#{key}': #{e.message})"
            end
          else
            STDERR.puts "*** WARNING: #{filename}: configuration key '#{key}' is not supported"
            result[key] = val
          end
        end

        result
      end

      # Many options make Passenger Standalone run, load, read or write
      # something that the option names, or choose which user to run as. When
      # it runs as root, whoever controls the app's config file could therefore
      # gain root. So when running as root, refuse the file unless only root
      # (or a trusted system group, see `trusted_system_gids`) can modify it
      # and the directories above it.
      #
      # `stat` must describe the opened file, so that the file can't be
      # swapped between this check and the read.
      def check_root_controlled_config_file!(filename, stat)
        return if Process.euid != 0

        trusted_gids = trusted_system_gids
        if path_stat_modifiable_by_others?(stat, [ 0 ], trusted_gids, true)
          problem = "the file itself can be modified by users other than root"
        elsif dir = find_dir_modifiable_by_others(filename, [ 0 ], trusted_gids)
          problem = "#{dir} can be modified by users other than root"
        else
          return
        end

        raise ConfigLoadError, "refusing to load #{filename}: #{problem}. " \
          "Because #{PROGRAM_NAME} Standalone is running as root, this file and " \
          "every directory above it must be owned by root and not writable by " \
          "others (group-writable only by group #{TRUSTED_SYSTEM_GROUP_NAMES.join(', ')}). " \
          "Please change the owner and permissions, or pass the options on the " \
          "command line instead and remove this file."
      end

      def load_env_config!
        begin
          load_env_config
        rescue ConfigUtils::ConfigLoadError => e
          abort "*** ERROR: #{e.message}"
        end
      end

      def load_env_config
        config = {}
        pwd = Dir.logical_pwd

        ENV.each_pair do |name, value|
          next if name !~ /^PASSENGER_(.+)/
          key = $1.downcase.to_sym
          spec_item = CONFIG_NAME_INDEX[key]
          next if !spec_item
          next if !config_type_supported_in_envvar?(spec_item[:type])
          next if value.empty?

          begin
            config[key] = parse_config_value(spec_item, value, pwd)
          rescue ConfigLoadError => e
            raise ConfigLoadError, "cannot parse environment variable '#{name}' " \
              "(#{e.message})"
          end
        end

        config
      end

      def add_option_parser_options_from_config_spec(parser, spec, options)
        spec.each do |spec_item|
          next if spec_item[:cli].nil?
          args = []

          if spec_item[:short_cli]
            args << spec_item[:short_cli]
          end

          args << make_long_cli_switch(spec_item)

          if type = determine_cli_switch_type(spec_item)
            args << type
          end

          args << format_cli_switch_description(spec_item)

          cli_parser = make_cli_switch_parser(parser, spec_item, options)

          parser.on(*args, &cli_parser)
        end
      end

      # We want the command line options to override the options in the local
      # config file, but the local config file could only be parsed when the
      # command line options have been parsed. This method remerges all the
      # config options from different sources so that options are overridden
      # according to the following order:
      #
      # - CONFIG_DEFAULTS
      # - global config file
      # - local config file
      # - environment variables
      # - command line options
      def remerge_all_config(global_options, local_options, env_options, parsed_options)
        CONFIG_DEFAULTS.merge(remerge_all_config_without_defaults(
          global_options, local_options, env_options, parsed_options))
      end

      def remerge_all_config_without_defaults(global_options, local_options, env_options, parsed_options)
        global_options.
          merge(local_options).
          merge(env_options).
          merge(parsed_options)
      end

      # Groups that may have write access to files and directories that
      # Passenger Standalone relies on when running as root. These system
      # groups only contain administrators. Trusting them keeps common system
      # directories usable, such as Ubuntu's /var/log (group syslog).
      TRUSTED_SYSTEM_GROUP_NAMES = %w[root wheel adm syslog].freeze

      # The gids of TRUSTED_SYSTEM_GROUP_NAMES that exist, plus gid 0.
      # Mirrors getTrustedSystemGroups() in PathSecurityCheck.h.
      def trusted_system_gids
        gids = [ 0 ]
        TRUSTED_SYSTEM_GROUP_NAMES.each do |name|
          begin
            gids << Etc.getgrnam(name).gid
          rescue ArgumentError
            # The group doesn't exist on this system.
          end
        end
        gids.uniq
      end

      # Returns a directory through which a non-root user could make a root
      # process that writes to `path` write to a different file instead, or
      # nil if there is none. See `find_dir_modifiable_by_others`.
      def find_dir_modifiable_by_non_root(path)
        find_dir_modifiable_by_others(path, [ 0 ], trusted_system_gids)
      end

      # Returns a directory through which someone other than the trusted users
      # and groups could make a process that writes to `path` write to a
      # different file instead, or nil if there is none. That is possible if
      # they can modify the file's directory or any directory above it: they
      # can then put a symlink in place of the file or of a directory on the
      # way. For example, a root process that writes a log file in an app
      # directory owned by the app's user could be made to append to
      # /etc/ld.so.preload.
      #
      # A directory is safe if it's owned by one of `trusted_uids`, is only
      # group-writable if its group is in `trusted_gids`, and isn't
      # world-writable. Sticky directories (such as /tmp) only protect entries
      # that others don't own, so they are safe above the parent directory but
      # not as the parent itself: there, others can create the file name first.
      #
      # Directories are checked both as written in `path` and after resolving
      # symlinks. Normal Unix permissions are checked; ACLs are not. Mirrors
      # findDirModifiableByOthers() in PathSecurityCheck.h. The trusted users
      # and groups are parameters so that tests can run without root.
      def find_dir_modifiable_by_others(path, trusted_uids, trusted_gids)
        path = File.absolute_path(path)
        parent = File.dirname(path)
        parents = [ parent ]
        begin
          # If the file exists and is a symlink, then the directories of its
          # target matter too.
          parents << File.dirname(File.realpath(path))
        rescue SystemCallError
          begin
            parents << File.realpath(parent)
          rescue SystemCallError
            # The parent doesn't exist (yet), so only its ancestors matter.
          end
        end

        parents.uniq.each do |dir|
          is_parent = true
          loop do
            if dir_modifiable_by_others?(dir, trusted_uids, trusted_gids, is_parent)
              return dir
            end
            break if dir == '/'
            dir = File.dirname(dir)
            is_parent = false
          end
        end
        nil
      end

      def find_pid_and_log_file(execution_root, options)
        if !options[:socket_file].nil?
          pid_basename = 'passenger.pid'
          log_basename = 'passenger.log'
        else
          pid_basename = "passenger.#{options[:port]}.pid"
          log_basename = "passenger.#{options[:port]}.log"
        end
        if File.directory?("#{execution_root}/tmp/pids")
          options[:pid_file] ||= "#{execution_root}/tmp/pids/#{pid_basename}"
        else
          options[:pid_file] ||= "#{execution_root}/#{pid_basename}"
        end
        if File.directory?("#{execution_root}/log")
          options[:log_file] ||= "#{execution_root}/log/#{log_basename}"
        else
          options[:log_file] ||= "#{execution_root}/#{log_basename}"
        end
      end


    private
      def dir_modifiable_by_others?(dir, trusted_uids, trusted_gids, is_parent)
        begin
          stat = File.stat(dir)
        rescue SystemCallError
          # Doesn't exist or can't be checked. A missing directory can only be
          # created through its parent, which is checked separately.
          return false
        end
        path_stat_modifiable_by_others?(stat, trusted_uids, trusted_gids, is_parent)
      end

      # Pass `is_parent` true for a file, and for the directory that contains
      # the path being checked: the sticky bit only protects the directories
      # above that (see `find_dir_modifiable_by_others`).
      def path_stat_modifiable_by_others?(stat, trusted_uids, trusted_gids, is_parent)
        return true if !trusted_uids.include?(stat.uid)
        writable = ((stat.mode & 0o020) != 0 && !trusted_gids.include?(stat.gid)) ||
          (stat.mode & 0o002) != 0
        writable && (is_parent || !stat.sticky?)
      end

      def config_type_supported_in_envvar?(type)
        type == :string || type == :integer || type == :boolean ||
          type == :path || type == :hostname
      end

      def parse_config_value(spec_item, value, base_dir)
        if parser = spec_item[:config_value_parser]
          return parser.call(value, base_dir)
        end

        case spec_item[:type]
        when :string
          value.to_s
        when :integer
          value = value.to_i
          if spec_item[:min] && value < spec_item[:min]
            raise ConfigLoadError, "value must be greater than or equal to #{spec_item[:min]}"
          else
            value
          end
        when :boolean
          value = value.to_s.downcase
          value == 'true' || value == 'yes' || value == 'on' || value == '1'
        when :path
          File.absolute_logical_path(value.to_s, base_dir)
        when :array
          if value.is_a?(Array)
            value
          else
            raise ConfigLoadError, "array expected"
          end
        when :map
          if value.is_a?(Hash)
            value
          else
            raise ConfigLoadError, "map expected"
          end
        when :hostname
          begin
            resolve_hostname(value)
          rescue SocketError => e
            raise ConfigLoadError, "hostname #{value} cannot be resolved: #{e}"
          end
        else
          raise ArgumentError, "Unsupported type #{spec_item[:type]}"
        end
      end

      def make_long_cli_switch(spec_item)
        case spec_item[:type]
        when :string, :integer, :path, :array, :map, :hostname
          "#{spec_item[:cli]} #{spec_item[:type_desc]}"
        when :boolean
          spec_item[:cli]
        else
          raise ArgumentError,
            "Cannot create long CLI switch for type #{spec_item[:type]}"
        end
      end

      def determine_cli_switch_type(spec_item)
        case spec_item[:type]
        when :string, :path, :array, :map, :hostname
          String
        when :integer
          Integer
        when :boolean
          nil
        else
          raise ArgumentError,
            "Cannot determine CLI switch type for #{spec_item[:type]}"
        end
      end

      def format_cli_switch_description(spec_item)
        desc = spec_item[:desc]
        return '(no description)' if desc.nil?
        result = desc.gsub("\n", "\n" + ' ' * 37)
        result.gsub!('%DEFAULT%', (spec_item[:default] || 'N/A').to_s)
        result
      end

      def make_cli_switch_parser(parser, spec_item, options)
        if cli_parser = spec_item[:cli_parser]
          lambda do |value|
            cli_parser.call(options, value)
          end
        elsif spec_item[:type] == :integer
          lambda do |value|
            if spec_item[:min] && value < spec_item[:min]
              abort "*** ERROR: you may only specify for #{spec_item[:cli]} " \
                "a number greater than or equal to #{spec_item[:min]}"
            end
            options[spec_item[:name]] = value
          end
        elsif spec_item[:type] == :path
          lambda do |value|
            options[spec_item[:name]] = File.absolute_logical_path(value,
              Dir.logical_pwd)
          end
        elsif spec_item[:type] == :boolean
          lambda do |value|
            options[spec_item[:name]] = true
          end
        elsif spec_item[:type] == :hostname
          lambda do |value|
            begin
              options[spec_item[:name]] = resolve_hostname(value)
            rescue SocketError => e
              abort "*** ERROR: the hostname passed to #{spec_item[:cli]}, #{value}, cannot be resolved: #{e}"
            end
          end
        else
          lambda do |value|
            options[spec_item[:name]] = value
          end
        end
      end

      def resolve_hostname(hostname)
        # We resolve the hostname into an IP address during configuration loading
        # because different components in the system (Nginx, Passenger core) may
        # resolve hostnames differently. If a hostname resolves to multiple addresses
        # (for example, to an IPv6 and an IPv4 address) then different components may
        # pick a different address as 'winner'. By resolving the hostname here, we
        # guarantee consistent behavior.
        #
        # Furthermore, `rails server` defaults to setting the hostname to 'localhost'.
        # But the user almost certainly doesn't explicitly want it to resolve to an IPv6
        # address because most tools work better with IPv4 and because `http://[::1]:3000`
        # just looks weird. So we special case 'localhost' and resolve it to 127.0.0.1.
        if hostname.downcase == 'localhost'
          '127.0.0.1'
        else
          Socket.getaddrinfo(hostname, nil).first[3]
        end
      end

    end

  end # module Standalone

end # module PhusionPassenger
