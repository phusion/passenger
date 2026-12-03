require File.expand_path(File.dirname(__FILE__) + '/../spec_helper')
PhusionPassenger.require_passenger_lib 'standalone/config_utils'
require 'tmpdir'
require 'json'
require 'etc'

module PhusionPassenger

module Standalone

describe ConfigUtils do
  describe '.load_local_config_file!' do
    before :each do
      @app_dir = Dir.mktmpdir('app-')
      @config_file = "#{@app_dir}/Passengerfile.json"
    end

    after :each do
      FileUtils.rm_rf(@app_dir)
    end

    def write_config(config, mode = 0644)
      File.write(@config_file, JSON.generate(config))
      File.chmod(mode, @config_file)
    end

    def load_config
      options = {}
      ConfigUtils.load_local_config_file!(@app_dir, options)
      options
    end

    # The files that these tests create are owned by the (non-root) user
    # running the tests. These helpers pretend that Passenger Standalone runs
    # as root, and optionally that the file is owned by root.
    def pretend_running_as_root
      allow(Process).to receive(:euid).and_return(0)
    end

    def pretend_file_owned_by_root
      allow_any_instance_of(File::Stat).to receive(:uid).and_return(0)
    end

    context 'when running as root' do
      before :each do
        pretend_running_as_root
      end

      it 'refuses privileged options from a file not owned by root' do
        write_config('nginx_bin' => '/home/app/evil', 'log_file' => '/etc/cron.d/x',
          'port' => 3001)
        expect { load_config }.to raise_error(ConfigUtils::ConfigLoadError,
          /nginx_bin, log_file.*owned by root/m)
      end

      it 'refuses unknown options from a file not owned by root' do
        # Unknown options are still passed on, and the Nginx config template
        # uses some of them.
        write_config('spawn_dir' => '/etc')
        expect { load_config }.to raise_error(ConfigUtils::ConfigLoadError, /spawn_dir/)
      end

      it 'refuses privileged options from a root-owned file that others can write to' do
        pretend_file_owned_by_root
        write_config({ 'nginx_bin' => '/home/app/evil' }, 0664)
        expect { load_config }.to raise_error(ConfigUtils::ConfigLoadError, /nginx_bin/)
      end

      it 'accepts other options from a file not owned by root' do
        write_config('port' => 3001, 'ruby' => '/usr/bin/ruby3.2',
          'envvars' => { 'FOO' => 'bar' })
        load_config.should include(port: 3001, ruby: '/usr/bin/ruby3.2',
          envvars: { 'FOO' => 'bar' })
      end

      it 'accepts privileged options from a root-owned file that only root can write to' do
        pretend_file_owned_by_root
        write_config('nginx_bin' => '/usr/sbin/nginx', 'log_file' => '/var/log/app.log')
        load_config.should include(nginx_bin: '/usr/sbin/nginx',
          log_file: '/var/log/app.log')
      end
    end

    it 'accepts privileged options when not running as root' do
      allow(Process).to receive(:euid).and_return(Process.uid == 0 ? 1000 : Process.uid)
      write_config('nginx_bin' => '/usr/sbin/nginx')
      load_config.should include(nginx_bin: '/usr/sbin/nginx')
    end
  end
end

describe ConfigUtils, '.find_dir_modifiable_by_user' do
  # These tests run as a normal user, so they use that user as the "app user".
  let(:username) { Etc.getpwuid(Process.uid).name }

  before :each do
    @user_dir = Dir.mktmpdir('user-')
  end

  after :each do
    FileUtils.rm_rf(@user_dir)
  end

  def find(path)
    ConfigUtils.find_dir_modifiable_by_user(path, username)
  end

  it "returns the file's directory if the user owns it" do
    find("#{@user_dir}/passenger.log").should == @user_dir
  end

  it 'returns an ancestor directory that the user owns' do
    find("#{@user_dir}/does/not/exist/passenger.log").should == @user_dir
  end

  it 'checks the directories that a symlink in the path goes through' do
    File.symlink('/usr/share', "#{@user_dir}/link")
    find("#{@user_dir}/link/passenger.log").should == @user_dir
  end

  it 'returns nil if only root can modify the directories' do
    skip 'requires /usr/share to be owned by root' if File.stat('/usr/share').uid != 0
    find('/usr/share/passenger.log').should be_nil
  end

  it 'returns a sticky world-writable directory if it is the parent' do
    # The user can't replace others' entries there, but can create the file
    # name first, as a symlink.
    find('/tmp/passenger.log').should == '/tmp'
  end
end

end # module Standalone

end # module PhusionPassenger
