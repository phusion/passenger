source_root = File.expand_path('../..', File.dirname(__FILE__))
$LOAD_PATH.unshift("#{source_root}/src/ruby_supportlib")
require 'phusion_passenger'
PhusionPassenger.locate_directories
PhusionPassenger.require_passenger_lib 'constants'
PhusionPassenger.require_passenger_lib 'platform_info/binary_compatibility'
require 'tmpdir'
require 'fileutils'
require 'webrick'
require 'thread'
require 'open-uri'
require 'json'
require 'shellwords'
require 'etc'
require 'net/http'
require 'socket'

ENV['PATH'] = "#{PhusionPassenger.bin_dir}:#{ENV['PATH']}"
# This environment variable changes Passenger Standalone's behavior,
# so ensure that it's not set.
ENV.delete('PASSENGER_DEBUG')
ENV['PASSENGER_DOWNLOAD_NATIVE_SUPPORT_BINARY'] = '0'
ENV['PASSENGER_COMPILE_NATIVE_SUPPORT_BINARY']  = '0'

module PhusionPassenger

describe 'Passenger Standalone' do
  let(:version) { PhusionPassenger::VERSION_STRING }
  let(:nginx_version) { PhusionPassenger::PREFERRED_NGINX_VERSION }
  let(:compat_id) { PhusionPassenger::PlatformInfo.cxx_binary_compatibility_id }

  def sh(*command)
    if !system(*command)
      abort "Command failed: #{command.join(' ')}"
    end
  end

  def capture_output(command)
    output = `#{command} 2>&1`.strip
    output.force_encoding(Encoding::UTF_8)

    if $?.exitstatus == 0
      output
    else
      abort "Command #{command} exited with status #{$?.exitstatus}; output:\n#{output}"
    end
  end

  def start_server(document_root)
    server = WEBrick::HTTPServer.new(BindAddress: '127.0.0.1',
      Port: 0,
      DocumentRoot: document_root,
      Logger: WEBrick::Log.new('/dev/null'),
      AccessLog: [])
    Thread.new do
      Thread.current.abort_on_exception = true
      server.start
    end
    [ server, "http://127.0.0.1:#{server.config[:Port]}" ]
  end

  def create_tarball(filename, contents = nil)
    filename = File.expand_path(filename)
    Dir.mktmpdir('tarball-') do |tarball_dir|
      Dir.chdir(tarball_dir) do
        if block_given?
          yield
        else
          contents.each do |content_name|
            create_file(content_name)
          end
        end
        sh 'tar', '-czf', filename, '.'
      end
    end
  end

  def create_dummy_support_binaries
    Dir.mkdir('support-binaries') if !File.exist?('support-binaries')
    File.open("support-binaries/#{AGENT_EXE}", 'w') do |f|
      f.puts '#!/usr/bin/env bash'
      f.puts 'echo PASS'
    end
    File.chmod(0755, "support-binaries/#{AGENT_EXE}")
  end

  def create_dummy_nginx_binary
    File.open('PassengerWebHelper', 'w') do |f|
      f.puts '#!/usr/bin/env bash'
      f.puts 'echo nginx version: 1.0.0'
    end
    File.chmod(0755, 'PassengerWebHelper')
  end

  def create_file(filename, contents = nil)
    File.open(filename, 'wb') do |f|
      f.write(contents) if contents
    end
  end

  # `passenger start -d` returns before the daemon has finished starting, and
  # the daemon still opens the log file by path. The temp dir toucher is
  # started last, and writes its PID file after opening the log file.
  # `tmpdir` is the TMPDIR that Passenger Standalone was started with.
  def wait_until_started(tmpdir)
    deadline = Time.now + 30
    while Dir["#{tmpdir}/passenger-standalone.*/temp_dir_toucher.pid"].empty?
      raise 'Passenger Standalone did not finish starting' if Time.now > deadline
      sleep 0.1
    end
  end

  specify "invoking 'passenger' without an argument is equivalent to 'passenger help'" do
    output = capture_output('passenger')
    output.should == capture_output('passenger help')
  end

  specify "'passenger --help' is equivalent to 'passenger help'" do
    output = capture_output('passenger')
    output.should == capture_output('passenger help')
  end

  specify "'passenger --version' displays the version number" do
    output = capture_output('passenger --version')
    output.should =~ /#{Regexp.escape PhusionPassenger::VERSION_STRING}$/
  end

  describe 'start command' do
    AGENT_BINARY_DOWNLOAD_MESSAGE = "--> Downloading a #{PROGRAM_NAME} agent binary for your platform"
    AGENT_BINARY_COMPILE_MESSAGE  = "Compiling #{PROGRAM_NAME} agent"
    NGINX_BINARY_INSTALL_MESSAGE  = 'Installing Nginx'

    def test_serving_application(passenger_command)
      Dir.mktmpdir do |tmpdir|
        Dir.chdir(tmpdir) do
          File.open('config.ru', 'w') do |f|
            f.write(%Q(
              app = lambda do |env|
                [200, { "Content-Type" => "text/plain" }, ["ok"]]
              end
              run app
            ))
          end
          Dir.mkdir('public')
          Dir.mkdir('tmp')
          capture_output("#{passenger_command} -p 4000 -d --disable-turbocaching --disable-security-update-check")
          begin
            if RUBY_VERSION >= '2.5'
              URI.open('http://127.0.0.1:4000/') do |f|
                f.read.should == 'ok'
              end
            else
              open('http://127.0.0.1:4000/') do |f|
                f.read.should == 'ok'
              end
            end
          ensure
            sh('passenger stop -p 4000')
          end
        end
      end
    end

    context 'if the runtime is not installed' do
      before :each do
        # Prevent concurrent usage of ~/.passenger
        lock_path = File.expand_path("~/#{USER_NAMESPACE_DIRNAME}.lock")
        @lock = File.open(lock_path, 'w')
        @lock.flock(File::LOCK_EX)

        @user_dir = File.expand_path("~/#{USER_NAMESPACE_DIRNAME}")
        if File.exist?('buildout.old')
          raise 'buildout.old exists. Please fix this first.'
        end
        if File.exist?("#{@user_dir}.old")
          raise "#{@user_dir}.old exists. Please fix this first."
        end
        if PhusionPassenger.build_system_dir
          FileUtils.mv("#{PhusionPassenger.build_system_dir}/buildout",
            "#{PhusionPassenger.build_system_dir}/buildout.old")
        end
        if File.exist?(@user_dir)
          FileUtils.mv(@user_dir, "#{@user_dir}.old")
        end
      end

      after :each do
        if PhusionPassenger.build_system_dir
          if File.exist?("#{PhusionPassenger.build_system_dir}/buildout.old")
            FileUtils.rm_rf("#{PhusionPassenger.build_system_dir}/buildout")
            FileUtils.mv("#{PhusionPassenger.build_system_dir}/buildout.old",
              "#{PhusionPassenger.build_system_dir}/buildout")
          end
        end
        if File.exist?("#{@user_dir}.old")
          FileUtils.rm_rf(@user_dir)
          FileUtils.mv("#{@user_dir}.old", @user_dir)
        end
        @lock.close if @lock
      end

      context 'when natively packaged' do
        it 'tries to install the runtime' do
          command = 'passenger start --no-install-runtime --runtime-check-only'
          `#{command} 2>&1`.should include('Refusing to install')
        end

        it 'starts a server which serves the application' do
          FileUtils.mkdir_p '../buildout/testlogs'
          output = capture_output('passenger start --runtime-check-only')
          output.should include(AGENT_BINARY_DOWNLOAD_MESSAGE)
          output.should include(NGINX_BINARY_INSTALL_MESSAGE)
          test_serving_application('passenger start')
        end
      end

      context 'when custom packaged' do
        before :each do
          @tmpdir = Dir.mktmpdir
          sh 'passenger-config --make-locations-ini --for-packaging-method=deb ' +
            "> '#{@tmpdir}/locations.ini'"
          ENV['PASSENGER_LOCATION_CONFIGURATION_FILE'] = "#{@tmpdir}/locations.ini"
        end

        after :each do
          ENV.delete('PASSENGER_LOCATION_CONFIGURATION_FILE')
          FileUtils.remove_entry_secure(@tmpdir)
        end

        it 'tries to install the runtime' do
          command = 'passenger start --no-install-runtime --runtime-check-only'
          `#{command} 2>&1`.should include('Refusing to install')
        end

        it 'starts a server which serves the application' do
          FileUtils.mkdir_p '../buildout/testlogs'
          output = capture_output('passenger start --runtime-check-only')
          output.should include(AGENT_BINARY_DOWNLOAD_MESSAGE)
          output.should include(NGINX_BINARY_INSTALL_MESSAGE)
          test_serving_application('passenger start')
        end
      end

      # TODO: move these tests to config/install_standalone_runtime_command_spec.rb

      # before :each do
      #   @runtime_dir = Dir.mktmpdir
      #   @webroot = Dir.mktmpdir
      #   @server, @base_url = start_server(@webroot)

      #   Dir.mkdir("#{@webroot}/#{version}")
      #   Dir.chdir("#{@webroot}/#{version}") do
      #     create_tarball("webhelper-#{nginx_version}-#{compat_id}.tar.gz") do
      #       create_dummy_nginx_binary
      #     end
      #     create_tarball("support-#{compat_id}.tar.gz") do
      #       FileUtils.mkdir_p("support-binaries")
      #       FileUtils.mkdir_p("cxx_supportlib/libpassenger_common/ApplicationPool2")
      #       create_file("cxx_supportlib/libboost_oxt.a")
      #       create_file("cxx_supportlib/libpassenger_common/ApplicationPool2/Implementation.o")
      #       create_dummy_support_binaries
      #     end
      #   end

      #   create_file("#{PhusionPassenger.resources_dir}/release.txt")
      # end

      # after :each do
      #   @server.stop
      #   File.unlink("#{PhusionPassenger.resources_dir}/release.txt")
      #   FileUtils.remove_entry_secure(@webroot)
      #   FileUtils.remove_entry_secure(@runtime_dir)
      # end

      # context "when originally packaged" do
      #   it "downloads binaries from the Internet" do
      #     @output = capture_output("passenger start " +
      #       "--runtime-dir '#{@runtime_dir}' " +
      #       "--runtime-check-only " +
      #       "--binaries-url-root '#{@base_url}'")
      #     @output.should include(SUPPORT_BINARIES_DOWNLOAD_MESSAGE)
      #     @output.should include(NGINX_BINARY_DOWNLOAD_MESSAGE)
      #     @output.should_not include(NGINX_SOURCE_DOWNLOAD_MESSAGE)
      #     @output.should_not include(COMPILING_MESSAGE)
      #   end

      #   it "builds the runtime if downloading fails" do
      #     # Yes, we're testing the entire build system here.
      #     command = "passenger start " +
      #       "--runtime-dir '#{@runtime_dir}' " +
      #       "--binaries-url-root '#{@base_url}/wrong'"
      #     @output = capture_output("#{command} --runtime-check-only")
      #     @output.should include(SUPPORT_BINARIES_DOWNLOAD_MESSAGE)
      #     @output.should include(NGINX_BINARY_DOWNLOAD_MESSAGE)
      #     @output.should include(NGINX_SOURCE_DOWNLOAD_MESSAGE)
      #     @output.should include(COMPILING_MESSAGE)

      #     test_serving_application(command)
      #   end

      #   specify "if the downloaded support binaries work but the downloaded web helper binary doesn't, " +
      #     "and web helper compilation doesn't succeed the first time, then web helper compilation " +
      #     "succeeds the second time" do
      #     Dir.chdir("#{@webroot}/#{version}") do
      #       create_tarball("support-#{compat_id}.tar.gz") do
      #         FileUtils.cp_r(Dir["#{PhusionPassenger.build_system_dir}/buildout/*"],
      #           ".")
      #       end
      #       create_tarball("webhelper-#{nginx_version}-#{compat_id}.tar.gz") do
      #         create_file("PassengerWebHelper",
      #           "#!/bin/sh\n" +
      #           "exit 1\n")
      #       end
      #     end

      #     # Temporarily make Passenger Standalone think our runtime is
      #     # not compiled.
      #     File.rename("#{PhusionPassenger.build_system_dir}/buildout",
      #       "#{PhusionPassenger.build_system_dir}/buildout.renamed")
      #     begin
      #       command = "passenger start " +
      #         "--runtime-dir '#{@runtime_dir}' " +
      #         "--binaries-url-root '#{@base_url}'"

      #       @output = `#{command} --runtime-check-only --no-compile-runtime 2>&1`
      #       $?.exitstatus.should_not == 0
      #       @output.should include(SUPPORT_BINARIES_DOWNLOAD_MESSAGE)
      #       @output.should include("All good\n")
      #       @output.should include(NGINX_BINARY_DOWNLOAD_MESSAGE)
      #       @output.should include("Not usable, will compile from source")
      #       @output.should include("Refusing to compile the Phusion Passenger Standalone runtime")

      #       @output = capture_output("#{command} --runtime-check-only")
      #       @output.should include(NGINX_SOURCE_DOWNLOAD_MESSAGE)
      #       @output.should include(COMPILING_MESSAGE)
      #       File.exist?("#{PhusionPassenger.build_system_dir}/buildout").should be_falsey

      #       test_serving_application("#{command} --no-compile-runtime")
      #       File.exist?("#{PhusionPassenger.build_system_dir}/buildout").should be_falsey
      #     ensure
      #       FileUtils.rm_rf("#{PhusionPassenger.build_system_dir}/buildout")
      #       File.rename("#{PhusionPassenger.build_system_dir}/buildout.renamed",
      #         "#{PhusionPassenger.build_system_dir}/buildout")
      #     end
      #   end
      # end

      # context "when custom packaged" do
      #   before :each do
      #     sh "passenger-config --make-locations-ini --for-packaging-method=deb " +
      #       "> '#{@runtime_dir}/locations.ini'"
      #     ENV['PASSENGER_LOCATION_CONFIGURATION_FILE'] = "#{@runtime_dir}/locations.ini"
      #     create_file("#{PhusionPassenger.lib_dir}/PassengerWebHelper")
      #   end

      #   after :each do
      #     ENV.delete('PASSENGER_LOCATION_CONFIGURATION_FILE')
      #     File.unlink("#{PhusionPassenger.lib_dir}/PassengerWebHelper")
      #   end

      #   it "downloads only the Nginx binary from the Internet" do
      #     File.rename("#{@webroot}/#{version}/webhelper-#{nginx_version}-#{compat_id}.tar.gz",
      #       "#{@webroot}/#{version}/webhelper-0.0.1-#{compat_id}.tar.gz")
      #     @output = capture_output("passenger start " +
      #       "--runtime-dir '#{@runtime_dir}' " +
      #       "--runtime-check-only " +
      #       "--binaries-url-root '#{@base_url}' " +
      #       "--nginx-version 0.0.1")
      #     @output.should_not include(SUPPORT_BINARIES_DOWNLOAD_MESSAGE)
      #     @output.should include(NGINX_BINARY_DOWNLOAD_MESSAGE)
      #     @output.should_not include(NGINX_SOURCE_DOWNLOAD_MESSAGE)
      #     @output.should_not include(COMPILING_MESSAGE)
      #   end

      #   it "only builds Nginx if downloading fails" do
      #     # Yes, we're testing the build system here.
      #     command = "passenger start " +
      #       "--runtime-dir '#{@runtime_dir}' " +
      #       "--binaries-url-root '#{@base_url}' " +
      #       "--nginx-version 1.4.1"
      #     @output = capture_output("#{command} --runtime-check-only")
      #     @output.should_not include(SUPPORT_BINARIES_DOWNLOAD_MESSAGE)
      #     @output.should include(NGINX_BINARY_DOWNLOAD_MESSAGE)
      #     @output.should include(NGINX_SOURCE_DOWNLOAD_MESSAGE)
      #     @output.should include(COMPILING_MESSAGE)

      #     test_serving_application(command)
      #   end
      # end
    end

    context 'if the runtime is installed' do
      before :all do
        capture_output('passenger-config compile-nginx-engine')
      end

      it "doesn't download the runtime from the Internet" do
        command = 'passenger start --no-install-runtime --runtime-check-only'
        capture_output(command).should_not include(AGENT_BINARY_DOWNLOAD_MESSAGE)
      end

      it "doesn't build the runtime" do
        command = 'passenger start --no-install-runtime --runtime-check-only'
        capture_output(command).should_not include(AGENT_BINARY_COMPILE_MESSAGE)
      end

      it 'starts a server which serves the application' do
        test_serving_application('passenger start')
      end
    end

    it 'daemonizes if -d is given' do
      # Earlier tests already test this. This empty test here
      # is merely to show the intent of the tests, and to
      # speed up the test suite by preventing an unnecessary
      # compilation.
    end
  end

  describe 'Nginx config generation' do
    # Values with quotes and backslashes, which the config template must escape.
    let(:tricky_values) do
      {
        'environment' => "prod\\x'; passenger_app_log_file '/tmp/injected_marker",
        'envvars' => { "A'B" => "line1\nline2 'quoted' \\" },
      }
    end

    before :all do
      capture_output('passenger-config compile-nginx-engine')
    end

    # Renders the Nginx config for an app with the given Passengerfile.json,
    # without starting anything. Yields the output and exit status while the
    # app directory, which the config refers to, still exists.
    def render_nginx_config(passengerfile)
      Dir.mktmpdir('app-') do |app_dir|
        Dir.mkdir("#{app_dir}/public")
        File.write("#{app_dir}/config.ru", "run lambda { |env| [200, {}, ['ok']] }\n")
        File.write("#{app_dir}/Passengerfile.json", JSON.generate(passengerfile))
        output = `passenger start #{Shellwords.escape app_dir} --debug-nginx-config 2>&1`
        yield output, $?.exitstatus
      end
    end

    # Runs `nginx -t` on a config generated by Passenger Standalone, using
    # the system Nginx with the Passenger dynamic module from test/config.json.
    def nginx_config_valid?(nginx_bin, module_conf, config)
      Dir.mktmpdir('nginx-') do |prefix|
        Dir.mkdir("#{prefix}/logs")
        File.write("#{prefix}/nginx.conf", File.read(module_conf) + "\n" + config)
        output = `#{Shellwords.escape nginx_bin} -t -p #{Shellwords.escape prefix} \
          -c #{Shellwords.escape prefix}/nginx.conf 2>&1`
        STDERR.puts(output) if !$?.success?
        $?.success?
      end
    end

    it 'escapes quotes and backslashes in configured values' do
      render_nginx_config(tricky_values) do |output, status|
        status.should == 0
        # Note: within %q(), \\ stands for a single backslash.
        output.should include(%q(passenger_app_env 'prod\\\\x\'; passenger_app_log_file \'/tmp/injected_marker';))
        output.should include(%q(passenger_env_var 'A\'B' 'line1\nline2 \'quoted\' \\\\';))
      end
    end

    it 'generates a config with escaped values that Nginx accepts' do
      config = JSON.parse(File.read('config.json'))
      nginx_bin = config['nginx']
      module_conf = config['nginx_passenger_dynamic_module_conf_file']
      if !nginx_bin || !module_conf
        skip "set 'nginx' and 'nginx_passenger_dynamic_module_conf_file' in test/config.json"
      end
      render_nginx_config(tricky_values) do |output, status|
        status.should == 0
        nginx_config_valid?(nginx_bin, module_conf, output).should be_truthy
      end
    end

    it 'refuses a value containing a line break' do
      render_nginx_config(
        'environment' => "prod\n!~PASSENGER_APP_LOG_FILE: /tmp/injected_marker"
      ) do |output, status|
        status.should_not == 0
        output.should include('line break')
        output.should_not include('PASSENGER_APP_LOG_FILE: /tmp/injected_marker;')
      end
    end
  end

  describe 'when started as root' do
    # The app's user controls the app directory, which is where the PID and
    # log files go by default. With a symlink there, that user could make
    # root write the log (which contains the app's output) to any file.
    before :each do
      skip 'must be run as root' if Process.euid != 0
      @app_user = JSON.parse(File.read('config.json'))['normal_user_1']
      @root_dir = Dir.mktmpdir('root-only-')
      @victim = "#{@root_dir}/victim"
      File.write(@victim, "ORIGINAL\n")

      @app_dir = Dir.mktmpdir('app-')
      Dir.mkdir("#{@app_dir}/public")
      Dir.mkdir("#{@app_dir}/log")
      File.write("#{@app_dir}/config.ru", "run lambda { |env| [200, {}, ['ok']] }\n")
      File.symlink(@victim, "#{@app_dir}/log/passenger.4124.log")
      FileUtils.chown_R(@app_user, nil, @app_dir)

      # Separate from other Passenger instances, so that
      # `passenger-config reopen-logs` finds this one. Under /tmp to keep
      # Unix socket paths short enough on macOS (see 'log reopening').
      @state_dir = Dir.mktmpdir('state-', '/tmp')
      File.chmod(0o755, @state_dir)
      @env = "TMPDIR=#{Shellwords.escape @state_dir} " \
        "PASSENGER_INSTANCE_REGISTRY_DIR=#{Shellwords.escape @state_dir}"
    end

    after :each do
      if @app_dir
        system("#{@env} passenger stop #{Shellwords.escape @app_dir} -p 4124 >/dev/null 2>&1")
        FileUtils.rm_rf(@app_dir)
      end
      FileUtils.rm_rf(@root_dir) if @root_dir
      FileUtils.rm_rf(@state_dir) if @state_dir
    end

    def start(extra_args = '', user: @app_user)
      user_arg = user ? "--user #{Shellwords.escape user}" : ''
      output = `#{@env} passenger start #{Shellwords.escape @app_dir} --engine builtin \
        #{user_arg} -p 4124 -d \
        --disable-security-update-check --disable-anonymous-telemetry #{extra_args} 2>&1`
      [ output, $?.exitstatus ]
    end

    it 'refuses to write the PID and log file to a directory that a non-root user can modify' do
      output, status = start
      status.should_not == 0
      output.should include("#{@app_dir} can be modified by users other than root")
      File.read(@victim).should == "ORIGINAL\n"
    end

    it 'refuses such locations without --user too' do
      output, status = start(user: nil)
      status.should_not == 0
      output.should include("#{@app_dir} can be modified by users other than root")
      File.read(@victim).should == "ORIGINAL\n"
    end

    it 'refuses a Passengerfile.json that a non-root user can modify, whatever it sets' do
      File.write("#{@app_dir}/Passengerfile.json", JSON.generate('port' => 4124))
      FileUtils.chown(@app_user, nil, "#{@app_dir}/Passengerfile.json")
      output, status = start("--pid-file #{@root_dir}/passenger.pid " \
        "--log-file #{@root_dir}/passenger.log")
      status.should_not == 0
      output.should include("refusing to load #{@app_dir}/Passengerfile.json")
    end

    it 'refuses a root-owned Passengerfile.json in a directory that a non-root user can modify' do
      File.write("#{@app_dir}/Passengerfile.json", JSON.generate('port' => 4124))
      output, status = start("--pid-file #{@root_dir}/passenger.pid " \
        "--log-file #{@root_dir}/passenger.log")
      status.should_not == 0
      output.should include("#{@app_dir} can be modified by users other than root")
    end

    it 'starts if the PID and log file are in a directory that only root can modify' do
      output, status = start("--pid-file #{@root_dir}/passenger.pid " \
        "--log-file #{@root_dir}/passenger.log")
      status.should eq(0), output
      File.read(@victim).should == "ORIGINAL\n"
    end

    it 'refuses to reopen the log file in a directory that the user has since gained control of' do
      log_dir = Dir.mktmpdir('logs-')
      log_file = "#{log_dir}/passenger.log"
      output, status = start("--pid-file #{@root_dir}/passenger.pid --log-file #{log_file}")
      status.should eq(0), output
      wait_until_started(@state_dir)

      # Later, the log directory comes under the user's control (for example
      # through a recursive chown during a deploy). Then the log is rotated,
      # and the user puts a symlink where the new log file will be created.
      FileUtils.chown(@app_user, nil, log_dir)
      File.rename(log_file, "#{log_file}.1")
      File.symlink(@victim, log_file)
      File.lchown(Etc.getpwnam(@app_user).uid, nil, log_file)

      output = `#{@env} passenger-config reopen-logs 2>&1`
      $?.exitstatus.should_not == 0
      output.should include("#{log_dir} can be modified by users other than root")
      File.read(@victim).should == "ORIGINAL\n"
    ensure
      FileUtils.rm_rf(log_dir) if log_dir
    end

    it 'makes the agents refuse to reopen the log file in a directory that the user has since gained control of' do
      log_dir = Dir.mktmpdir('logs-')
      log_file = "#{log_dir}/passenger.log"
      output, status = start("--pid-file #{@root_dir}/passenger.pid --log-file #{log_file}")
      status.should eq(0), output
      wait_until_started(@state_dir)

      FileUtils.chown(@app_user, nil, log_dir)
      File.rename(log_file, "#{log_file}.1")
      File.symlink(@victim, log_file)
      File.lchown(Etc.getpwnam(@app_user).uid, nil, log_file)

      # Call the agents' API directly, as a custom log rotation setup might,
      # instead of through passenger-config (which checks this by itself).
      instance_dir = Dir["#{@state_dir}/passenger.*"].first
      password = File.read("#{instance_dir}/full_admin_password.txt")
      %w[watchdog_api core_api].each do |socket_name|
        request = Net::HTTP::Post.new('/reopen_logs.json')
        request.basic_auth('admin', password)
        socket = Net::BufferedIO.new(UNIXSocket.new("#{instance_dir}/agents.s/#{socket_name}"))
        begin
          request.exec(socket, '1.1', request.path)
          response = Net::HTTPResponse.read_new(socket)
          response.reading_body(socket, request.response_body_permitted?) { }
        ensure
          socket.close
        end
        response.code.should eq('500'), "#{socket_name}: #{response.body}"
        response.body.should include('INSECURE_LOG_FILE_LOCATION')
      end
      File.read(@victim).should == "ORIGINAL\n"
    ensure
      FileUtils.rm_rf(log_dir) if log_dir
    end
  end

  describe 'log reopening' do
    # `passenger-config reopen-logs` usually runs as root (from logrotate) and
    # makes root reopen the log file by path. This test runs as a normal user,
    # so it makes passenger-config believe that it runs as root. The agents
    # really run as the test user.
    before :each do
      # Not in the default temp dir: on macOS that's a long path under
      # /var/folders, which makes the instance directory's Unix socket paths
      # exceed the 104-byte limit there.
      @tmpdir = Dir.mktmpdir('reopen-', '/tmp')
      @env = "TMPDIR=#{Shellwords.escape @tmpdir} " \
        "PASSENGER_INSTANCE_REGISTRY_DIR=#{Shellwords.escape @tmpdir}"
      @app_dir = "#{@tmpdir}/app"
      Dir.mkdir(@app_dir)
      Dir.mkdir("#{@app_dir}/public")
      Dir.mkdir("#{@app_dir}/log")
      File.write("#{@app_dir}/config.ru", "run lambda { |env| [200, {}, ['ok']] }\n")
      @log_file = "#{@app_dir}/log/passenger.4127.log"
      @victim = "#{@tmpdir}/victim"
      File.write(@victim, "ORIGINAL\n")
      File.write("#{@tmpdir}/fake_root.rb", "def Process.euid; 0; end\n")

      capture_output("#{@env} passenger start #{Shellwords.escape @app_dir} " \
        '--engine builtin -p 4127 -d ' \
        '--disable-security-update-check --disable-anonymous-telemetry')
    end

    after :each do
      system("#{@env} passenger stop #{Shellwords.escape @app_dir} -p 4127 >/dev/null 2>&1")
      FileUtils.rm_rf(@tmpdir)
    end

    it 'refuses to reopen a log file in a directory that a non-root user can modify' do
      wait_until_started(@tmpdir)
      File.rename(@log_file, "#{@log_file}.1")
      File.symlink(@victim, @log_file)

      output = `#{@env} RUBYOPT=-r#{Shellwords.escape @tmpdir}/fake_root.rb \
        passenger-config reopen-logs 2>&1`
      $?.exitstatus.should_not == 0
      output.should include("#{@app_dir}/log can be modified by users other than root")
      File.read(@victim).should == "ORIGINAL\n"
    end
  end

  describe 'turbocaching with the builtin engine' do
    # The builtin engine serves a single app, so the turbocache key has no app
    # group. This makes sure that responses are still cached in that mode.
    before :each do
      @tmpdir = Dir.mktmpdir('turbocache-', '/tmp')
      @env = "TMPDIR=#{Shellwords.escape @tmpdir} " \
        "PASSENGER_INSTANCE_REGISTRY_DIR=#{Shellwords.escape @tmpdir}"
      @app_dir = "#{@tmpdir}/app"
      Dir.mkdir(@app_dir)
      Dir.mkdir("#{@app_dir}/public")
      File.write("#{@app_dir}/config.ru",
        "run lambda { |env| [200, { 'Content-Type' => 'text/plain', " \
        "'Cache-Control' => 'public, max-age=60' }, [env['HTTP_HOST']]] }\n")

      capture_output("#{@env} passenger start #{Shellwords.escape @app_dir} " \
        '--engine builtin -p 4128 -d ' \
        '--disable-security-update-check --disable-anonymous-telemetry')
      wait_until_started(@tmpdir)
    end

    after :each do
      system("#{@env} passenger stop #{Shellwords.escape @app_dir} -p 4128 >/dev/null 2>&1")
      FileUtils.rm_rf(@tmpdir)
    end

    it 'serves cacheable responses from the turbocache, keyed by the Host header' do
      # The turbocache is per core thread, and each request may land on another
      # thread. Repeat often enough to reach every thread.
      cache_hits = 0
      [ Etc.nprocessors * 4, 16 ].max.times do
        %w[a.test b.test].each do |host|
          response = Net::HTTP.start('127.0.0.1', 4128) do |http|
            http.get('/cacheable', 'Host' => host)
          end
          response.code.should == '200'
          response.body.should == host
          cache_hits += 1 if response['Age']
        end
      end
      cache_hits.should > 0
    end
  end

  describe 'help command' do
    it 'displays the available commands' do
      capture_output('passenger help').should include('Available commands:')
    end
  end
end

end # module PhusionPassenger
