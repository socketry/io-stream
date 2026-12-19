# frozen_string_literal: true

# Released under the MIT License.
# Copyright, 2026, by Samuel Williams.

require "io/stream/buffered"
require "openssl"

describe IO::Stream::Buffered do
	# A minimal IO-like object which returns or raises a scripted sequence of results from `read_nonblock`.
	class ScriptedIO
		def initialize(*results)
			@results = results
			@waited_writable = false
		end
		
		attr :waited_writable
		
		def read_nonblock(size, buffer, exception: false)
			result = @results.shift
			
			raise result if result.is_a?(Exception)
			return result unless result.is_a?(String)
			
			buffer ? buffer.replace(result) : result
		end
		
		def wait_writable(timeout = nil)
			@waited_writable = true
		end
		
		def timeout
			nil
		end
		
		def closed?
			false
		end
		
		def close
		end
	end
	
	with ".wrap" do
		it "enables sync on an IO-like object without buffered=" do
			io = Object.new
			def io.sync=(value)
				@sync = value
			end
			
			def io.sync
				@sync
			end
			
			stream = subject.wrap(io)
			
			expect(io.sync).to be == true
			expect(stream.io).to be_equal(io)
		end
		
		it "yields the stream and closes it after the block" do
			input, output = IO.pipe
			
			result = subject.wrap(output) do |stream|
				stream.write("Hello")
				stream.flush
				
				:done
			end
			
			expect(result).to be == :done
			expect(output).to be(:closed?)
			expect(input.read).to be == "Hello"
		ensure
			input&.close
			output&.close
		end
	end
	
	with "#to_io" do
		it "returns the underlying IO" do
			input, output = IO.pipe
			stream = subject.new(input)
			
			expect(stream.to_io).to be_equal(input)
		ensure
			input&.close
			output&.close
		end
	end
	
	with "an IO-like object without a timeout" do
		it "can be wrapped and read" do
			io = Object.new
			def io.read_nonblock(size, buffer, exception: false) = nil
			def io.closed? = false
			
			stream = subject.new(io)
			
			expect(stream.io).to be_equal(io)
			expect(stream.read_partial).to be_nil
		end
	end
	
	with "#sysread" do
		it "waits until writable when a read needs to write first" do
			# For example, a TLS read can require a write during renegotiation:
			io = ScriptedIO.new(:wait_writable, "Hello")
			stream = subject.new(io)
			
			expect(stream.read_partial).to be == "Hello"
			expect(io.waited_writable).to be == true
		end
		
		it "raises a connection reset error for an unexpected TLS end of file" do
			io = ScriptedIO.new(OpenSSL::SSL::SSLError.new("SSL_read: unexpected eof while reading"))
			stream = subject.new(io)
			
			expect{stream.read_partial}.to raise_exception(IO::Stream::ConnectionResetError)
		end
		
		it "raises a connection reset error when the connection is reset" do
			io = ScriptedIO.new(Errno::ECONNRESET.new)
			stream = subject.new(io)
			
			expect{stream.read_partial}.to raise_exception(IO::Stream::ConnectionResetError)
		end
		
		it "raises IOError when the underlying descriptor is closed" do
			io = ScriptedIO.new(Errno::EBADF.new)
			stream = subject.new(io)
			
			expect{stream.read_partial}.to raise_exception(IOError, message: be == "stream closed")
		end
	end
end
