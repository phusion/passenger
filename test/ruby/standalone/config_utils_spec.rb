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
    # as root, and that this user is as trusted as root.
    def pretend_running_as_root
      allow(Process).to receive(:euid).and_return(0)
    end

    def trust_test_user
      allow(ConfigUtils).to receive(:find_dir_modifiable_by_others).
        and_wrap_original { |m, path, uids, gids| m.call(path, uids + [ Process.uid ], gids) }
      allow(ConfigUtils).to receive(:path_stat_modifiable_by_others?).
        and_wrap_original do |m, stat, uids, gids, is_parent|
          m.call(stat, uids + [ Process.uid ], gids, is_parent)
        end
    end

    context 'when running as root' do
      before :each do
        pretend_running_as_root
      end

      it 'refuses a file not owned by root, whatever options it sets' do
        write_config('port' => 3001)
        expect { load_config }.to raise_error(ConfigUtils::ConfigLoadError,
          /refusing to load .*Passengerfile.json: the file itself/)
      end

      it 'refuses a root-owned file that others can write to' do
        trust_test_user
        File.chmod(0o755, @app_dir)
        write_config({ 'port' => 3001 }, 0o646)
        expect { load_config }.to raise_error(ConfigUtils::ConfigLoadError, /the file itself/)
      end

      it 'refuses a root-owned file in a directory that others can modify' do
        trust_test_user
        File.chmod(0o757, @app_dir)
        write_config('port' => 3001)
        expect { load_config }.to raise_error(ConfigUtils::ConfigLoadError,
          /#{Regexp.escape @app_dir} can be modified/)
      end

      it 'accepts a file that only root controls' do
        trust_test_user
        File.chmod(0o755, @app_dir)
        write_config('nginx_bin' => '/usr/sbin/nginx', 'log_file' => '/var/log/app.log')
        load_config.should include(nginx_bin: '/usr/sbin/nginx',
          log_file: '/var/log/app.log')
      end
    end

    it 'accepts any file when not running as root' do
      allow(Process).to receive(:euid).and_return(Process.uid == 0 ? 1000 : Process.uid)
      write_config({ 'nginx_bin' => '/usr/sbin/nginx' }, 0o666)
      load_config.should include(nginx_bin: '/usr/sbin/nginx')
    end
  end
end

describe ConfigUtils, '.find_dir_modifiable_by_others' do
  # These tests run as a normal user, so they trust that user as well as root
  # (who owns the temp dir's ancestors).
  let(:trusted_uids) { [ 0, Process.uid ] }

  before :each do
    @dir = Dir.mktmpdir('pathcheck-')
    File.chmod(0o755, @dir)
  end

  after :each do
    FileUtils.rm_rf(@dir)
  end

  def find(path, uids: trusted_uids, gids: [ 0 ])
    ConfigUtils.find_dir_modifiable_by_others(path, uids, gids)
  end

  def mkdir(path, mode)
    Dir.mkdir(path)
    File.chmod(mode, path)
  end

  it 'returns nil if only trusted users can modify the directories' do
    mkdir("#{@dir}/a", 0o755)
    find("#{@dir}/a/x.log").should be_nil
  end

  it 'returns a directory that an untrusted user owns' do
    mkdir("#{@dir}/a", 0o755)
    find("#{@dir}/a/x.log", uids: [ 0 ]).should == "#{@dir}/a"
  end

  it 'returns an ancestor directory that is writable by an untrusted group' do
    mkdir("#{@dir}/a", 0o775)
    mkdir("#{@dir}/a/b", 0o755)
    find("#{@dir}/a/b/x.log").should == "#{@dir}/a"
  end

  it 'accepts a directory that is writable by a trusted group' do
    mkdir("#{@dir}/a", 0o775)
    find("#{@dir}/a/x.log", gids: [ 0, File.stat("#{@dir}/a").gid ]).should be_nil
  end

  it 'returns a world-writable ancestor directory' do
    mkdir("#{@dir}/a", 0o757)
    mkdir("#{@dir}/a/b", 0o755)
    find("#{@dir}/a/b/x.log").should == "#{@dir}/a"
  end

  it 'treats sticky world-writable directories as safe, except as the parent' do
    mkdir("#{@dir}/a", 0o1777)
    mkdir("#{@dir}/a/b", 0o755)
    find("#{@dir}/a/b/x.log").should be_nil
    # Others can't replace entries they don't own in the parent, but can
    # create the file name first, as a symlink.
    find("#{@dir}/a/x.log").should == "#{@dir}/a"
  end

  it 'checks the directories that a symlink in the path goes through' do
    mkdir("#{@dir}/safe", 0o755)
    mkdir("#{@dir}/unsafe", 0o757)
    mkdir("#{@dir}/unsafe/target", 0o755)
    File.symlink("#{@dir}/unsafe/target", "#{@dir}/safe/link")
    find("#{@dir}/safe/link/x.log").should == "#{File.realpath(@dir)}/unsafe"
  end

  it 'checks the directories of the target if the file itself is a symlink' do
    mkdir("#{@dir}/safe", 0o755)
    mkdir("#{@dir}/unsafe", 0o757)
    File.write("#{@dir}/unsafe/x.log", '')
    File.symlink("#{@dir}/unsafe/x.log", "#{@dir}/safe/x.log")
    find("#{@dir}/safe/x.log").should == "#{File.realpath(@dir)}/unsafe"
  end
end

describe ConfigUtils, '.find_dir_modifiable_by_non_root' do
  it 'returns a sticky world-writable directory if it is the parent' do
    ConfigUtils.find_dir_modifiable_by_non_root('/tmp/passenger.log').should == '/tmp'
  end

  it 'returns nil if only root can modify the directories' do
    skip 'requires /usr/share to be root-controlled' if
      File.stat('/usr/share').uid != 0 || File.stat('/usr').uid != 0
    ConfigUtils.find_dir_modifiable_by_non_root('/usr/share/passenger.log').should be_nil
  end
end

end # module Standalone

end # module PhusionPassenger
