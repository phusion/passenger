require 'socket'
require 'securerandom'
require 'etc'

# Tests that the turbocache (the Passenger core's short-lived response cache)
# never serves one app's response for another app's request. See
# GHSA-q2j4-ch8r-whfq.
#
# The attack: a client gets the web server to route a request to the
# attacker's app while the request carries the victim's Host header. Without
# the app in the cache key, the attacker app's response is then stored under
# the victim's host, and the victim's cached responses are served to requests
# routed to the attacker app. How a client gets such a request routed depends
# on the web server, so the including context provides it.
#
# The including context must start a web server with turbocaching enabled
# that serves two Rack stub apps, and must define:
#
# - `@victim_host`: the name of the virtual host that serves the victim app.
# - `@victim_stub` and `@attacker_stub`: the two apps' stubs.
# - `turbocache_port`: the port that the victim's virtual host listens on.
# - `get_through_attacker_with_victim_host(path)`: sends a request that the
#   web server routes to the attacker app, with `@victim_host` as its Host
#   header. Use `turbocache_raw_get` to send it.
RSpec.shared_examples_for 'a turbocache shared by multiple apps' do
  # The turbocache is per core thread, and each request may land on another
  # thread. Repeat each step often enough to reach every thread.
  def turbocache_repeat_count
    [ Etc.nprocessors * 4, 16 ].max
  end

  def write_turbocache_app_names
    File.write("#{@victim_stub.full_app_root}/app_name.txt", 'victim')
    File.write("#{@attacker_stub.full_app_root}/app_name.txt", 'attacker')
  end

  # Sends a GET request over a raw socket, so that the request line and the
  # Host header can differ. Returns [headers, body].
  def turbocache_raw_get(request_target, host, port = turbocache_port)
    start_web_server_if_necessary
    socket = TCPSocket.new('127.0.0.1', port)
    begin
      socket.write("GET #{request_target} HTTP/1.1\r\n" \
        "Host: #{host}\r\n" \
        "Connection: close\r\n\r\n")
      response = socket.read
    ensure
      socket.close
    end
    head, body = response.split("\r\n\r\n", 2)
    status_line, *header_lines = head.split("\r\n")
    status_line.should =~ %r{\AHTTP/1\.\d 200 }
    headers = {}
    header_lines.each do |line|
      name, value = line.split(':', 2)
      headers[name.downcase] = value.strip
    end
    [ headers, body ]
  end

  def get_from_victim(path)
    turbocache_raw_get(path, @victim_host)
  end

  def unique_turbocacheable_path
    # A unique query string makes a fresh cache key, so that entries
    # left by other tests don't interfere.
    "/turbocacheable?#{SecureRandom.hex(8)}"
  end

  it "does not serve another app's response that was stored under the same Host and path" do
    write_turbocache_app_names
    path = unique_turbocacheable_path

    turbocache_repeat_count.times do
      _, body = get_through_attacker_with_victim_host(path)
      body.should == 'attacker'
    end
    turbocache_repeat_count.times do
      _, body = get_from_victim(path)
      body.should == 'victim'
    end
  end

  it "does not serve an app's cached response to a request routed to another app" do
    write_turbocache_app_names
    path = unique_turbocacheable_path

    cache_hits = 0
    turbocache_repeat_count.times do
      headers, body = get_from_victim(path)
      body.should == 'victim'
      cache_hits += 1 if headers.key?('age')
    end
    # Prove that the victim's response is in the cache, or this test
    # proves nothing.
    cache_hits.should > 0

    turbocache_repeat_count.times do
      _, body = get_through_attacker_with_victim_host(path)
      body.should == 'attacker'
    end
  end
end
