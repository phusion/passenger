# encoding: binary

require File.expand_path(File.dirname(__FILE__) + '/library')

app = lambda do |env|
  case env['PATH_INFO']
  when '/'
    params = Rack::Utils.parse_query(env['QUERY_STRING'])
    if params.include?('sleep_seconds')
      sleep params['sleep_seconds'].to_f
    end

    if File.exist?('front_page.txt')
      text_response(File.read('front_page.txt'))
    else
      text_response('front page')
    end
  when '/parameters'
    req = Rack::Request.new(env)
    method = env['REQUEST_METHOD']
    first = req.params['first']
    second = req.params['second']
    text_response("Method: #{method}\nFirst: #{first}\nSecond: #{second}\n")
  when '/chunked'
    chunks = [ "7\r\nchunk1\n\r\n", "7\r\nchunk2\n\r\n", "7\r\nchunk3\n\r\n", "0\r\n\r\n" ]
    [ 200, { 'Content-Type' => 'text/html', 'Transfer-Encoding' => 'chunked' }, chunks ]
  when '/pid'
    text_response(Process.pid)
  when /^\/env/
    body = ''
    env.sort.each do |key, value|
      body << "#{key} = #{value}\n"
    end
    text_response(body)
  when '/system_env'
    body = ''
    ENV.sort.each do |key, value|
      body << "#{key} = #{value}\n"
    end
    text_response(body)
  when '/touch_file'
    req = Rack::Request.new(env)
    filename = req.params['file']
    File.open(filename, 'w').close
    text_response('ok')
  when '/extra_header'
    [ 200, { 'Content-Type' => 'text/html', 'X-Foo' => 'Bar' }, [ 'ok' ] ]
  when '/cached'
    text_response('This is the uncached version of /cached')
  when '/turbocacheable'
    # A response that Passenger's turbocache stores. The body names the app
    # (from app_name.txt) so tests can tell which app produced it.
    body = File.read('app_name.txt')
    [ 200, { 'Content-Type' => 'text/plain', 'Content-Length' => body.bytesize.to_s,
      'Cache-Control' => 'public, max-age=60' }, [ body ] ]
  when '/upload_with_params'
    req = Rack::Request.new(env)
    name1 = req.params['name1'].b
    name2 = req.params['name2'].b
    file = req.params['data'][:tempfile]
    file.binmode
    text_response(
      "name 1 = #{name1}\n" <<
      "name 2 = #{name2}\n" <<
      "data = #{file.read}")
  when '/raw_upload_to_file'
    File.open(env['HTTP_X_OUTPUT'], 'w') do |f|
      while line = env['rack.input'].gets
        f.write(line)
        f.flush
      end
    end
    text_response('ok')
  when '/print_stderr'
    STDERR.puts 'hello world!'
    text_response('ok')
  when '/print_stdout_and_stderr'
    STDOUT.puts 'hello stdout!'
    sleep 0.1  # Give Passenger core some time to process stdout first.
    STDERR.puts 'hello stderr!'
    text_response('ok')
  when '/switch_protocol'
    if env['HTTP_UPGRADE'] != 'raw' || env['HTTP_CONNECTION'].downcase != 'upgrade'
      return [ 500, { 'Content-Type' => 'text/plain' }, [ 'Invalid headers' ] ]
    end
    env['rack.hijack'].call
    io = env['rack.hijack_io']
    begin
      io.write("Status: 101 Switching Protocols\r\n")
      io.write("Upgrade: raw\r\n")
      io.write("Connection: Upgrade\r\n")
      io.write("\r\n")
      while !io.eof?
        line = io.readline
        io.write("Echo: #{line}")
        io.flush
      end
    ensure
      io.close
    end
  when '/allocate_memory'
    $global_variable = ' ' * (1024 * 1024 * 125)
    text_response('ok')
  when '/sleep_until_exists'
    params = Rack::Utils.parse_query(env['QUERY_STRING'])
    name = params['name']
    File.open("waiting_#{name}", 'w')
    while !File.exist?(name)
      sleep 0.1
    end
    text_response('ok')
  else
    [ 404, { 'Content-Type' => 'text/plain' }, [ 'Unknown URI' ] ]
  end
end

run app
