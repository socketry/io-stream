# frozen_string_literal: true

# Released under the MIT License.
# Copyright, 2024-2026, by Samuel Williams.

require "io/stream/buffered"
require "tempfile"
require "timeout"

require "sus/fixtures/async/reactor_context"
require "sus/fixtures/openssl/verified_certificate_context"
require "sus/fixtures/openssl/valid_certificate_context"

describe IO::Stream::Buffered do
	# This constant is part of the public interface, but was renamed to `Async::IO::BLOCK_SIZE`.
	with "BLOCK_SIZE" do
		it "should exist and be reasonable" do
			expect(IO::Stream::BLOCK_SIZE).to be_within(1024...1024*1024)
		end
	end
	
	with "MAXIMUM_READ_SIZE" do
		it "should exist and be reasonable" do
			expect(IO::Stream::MAXIMUM_READ_SIZE).to be_within(1024*64..1024*64*512)
		end
	end
	
	with ".open" do
		let(:tempfile) {Tempfile.new("io_stream_buffered_test")}
		let(:test_file_path) {tempfile.path}
		
		after do
			tempfile.close
			tempfile.unlink
		end
		
		it "can open a file and return a buffered stream" do
			stream = IO::Stream::Buffered.open(test_file_path, "w+")
			
			expect(stream).to be_a(IO::Stream::Buffered)
			expect(stream.io).to be_a(File)
			
			stream.write("Hello, World!")
			stream.flush
			stream.close
			
			content = File.read(test_file_path)
			expect(content).to be == "Hello, World!"
		end
		
		it "can open a file with a block and auto-close" do
			result = nil
			stream_reference = nil
			
			# Create a separate tempfile for this test to avoid conflicts
			block_tempfile = Tempfile.new("io_stream_buffered_block_test")
			block_file_path = block_tempfile.path
			block_tempfile.close
			
			begin
				result = IO::Stream::Buffered.open(block_file_path, "w+") do |stream|
					stream_reference = stream
					
					expect(stream).to be_a(IO::Stream::Buffered)
					expect(stream.io).to be_a(File)
					
					stream.write("Block test data")
					stream.flush
					
					:block_result
				end
				
				# The block's return value should be returned
				expect(result).to be == :block_result
				
				# The stream should be automatically closed
				expect(stream_reference).to be(:closed?)
				
				# The file should contain the written data
				content = File.read(block_file_path)
				expect(content).to be == "Block test data"
			ensure
				File.unlink(block_file_path) if File.exist?(block_file_path)
			end
			expect(content).to be == "Block test data"
		end
		
		it "ensures stream is closed even when block raises an exception" do
			stream_reference = nil
			
			expect do
				IO::Stream::Buffered.open(test_file_path, "w+") do |stream|
					stream_reference = stream
					
					stream.write("Exception test")
					stream.flush
					
					raise StandardError, "Test exception"
				end
			end.to raise_exception(StandardError, message: be == "Test exception")
			
			# The stream should be closed despite the exception
			expect(stream_reference).to be(:closed?)
			
			# The file should still contain the written data
			content = File.read(test_file_path)
			expect(content).to be == "Exception test"
		end
	end
end

AUnidirectionalStream = Sus::Shared("a unidirectional stream") do
	it "should be able to read and write data" do
		server.write "Hello, World!"
		server.flush
		
		expect(client.read(13)).to be == "Hello, World!"
	end
	
	with "#buffered?" do
		it "should not be buffered" do
			expect(client.io).not.to be(:buffered?)
		end
	end
	
	with "#read" do
		it "can read zero length" do
			data = client.read(0)
			
			expect(data).to be == ""
			expect(data.encoding).to be == Encoding::BINARY
		end
		
		it "reads everything" do
			server.write "Hello World"
			server.close
			
			expect(client).to receive(:sysread).twice
			
			expect(client.read).to be == "Hello World"
			expect(client).to be(:eof?)
		end
		
		it "reads until finished" do
			server.close
			
			# Subsequent reads should return nil:
			expect(client.read(1)).to be_nil
			
			# Reading with no length should return an empty string:
			expect(client.read).to be == ""
		end
		
		it "reads only the amount requested" do
			server.write "Hello World"
			server.close
			
			expect(client).to receive(:sysread).once
			
			expect(client.read_partial(4)).to be == "Hell"
			expect(client).not.to be(:eof?)
			
			expect(client.read_partial(20)).to be == "o World"
		end
		
		it "times out when reading" do
			client.io.timeout = 0.001
			
			expect do
				client.read(1)
			end.to raise_exception(::IO::TimeoutError)
		end
		
		with "buffer parameter" do
			it "can read into a provided buffer" do
				server.write "Hello World!"
				server.close
				
				buffer = String.new("existing content")
				result = client.read(5, buffer)
				
				# Should return the same buffer object
				expect(result).to be_equal(buffer)
				# Buffer should contain the read data and have binary encoding
				expect(result).to be == "Hello"
				expect(result.encoding).to be == Encoding::BINARY
			end
			
			it "clears existing buffer content before reading" do
				server.write "Hello World!"
				server.close
				
				buffer = String.new("old data")
				result = client.read(5, buffer)
				
				expect(result).to be_equal(buffer)
				expect(result).to be == "Hello"
			end
			
			it "works with zero-length reads" do
				buffer = String.new("content")
				result = client.read(0, buffer)
				
				expect(result).to be_equal(buffer)
				expect(result).to be == ""
				expect(result.encoding).to be == Encoding::BINARY
			end
			
			it "works when reading entire stream" do
				server.write "Hello World!"
				server.close
				
				buffer = String.new
				result = client.read(nil, buffer)
				
				expect(result).to be_equal(buffer)
				expect(result).to be == "Hello World!"
			end
			
			it "works with partial reads spanning multiple buffer fills" do
				# Write more data than the typical buffer size to force multiple reads
				large_data = "A" * 1000 + "B" * 1000 + "C" * 1000
				server.write large_data
				server.close
				
				buffer = String.new
				result = client.read(2500, buffer)
				
				expect(result).to be_equal(buffer)
				expect(result.bytesize).to be == 2500
				expect(result).to be == large_data[0, 2500]
			end
			
			it "returns nil when stream is finished and buffer is empty" do
				server.close
				
				buffer = String.new("content")
				result = client.read(10, buffer)
				
				expect(result).to be_nil
				
				# Buffer should be cleared even when returning nil:
				expect(buffer).to be == ""
			end
		end
	end
	
	with "#peek" do
		it "can peek at the read buffer" do
			server.write "Hello World"
			server.close
			
			expect(client).to receive(:sysread).once
			
			expect(client.peek(4)).to be == "Hell"
			expect(client.peek(4)).to be == "Hell"
			
			expect(client.read_partial).to be == "Hello World"
		end
		
		it "peeks everything" do
			server.write "Hello World"
			server.close
			
			expect(client).to receive(:sysread).twice
			
			expect(client.peek).to be == "Hello World"
			expect(client.read).to be == "Hello World"
			expect(client).to be(:eof?)
		end
		
		it "peeks only the amount requested" do
			server.write "Hello World"
			server.close
			
			expect(client).to receive(:sysread).twice
			
			expect(client.peek(4)).to be == "Hell"
			expect(client.read_partial(4)).to be == "Hell"
			expect(client).not.to be(:eof?)
			
			expect(client.peek(20)).to be == "o World"
			expect(client.read_partial(20)).to be == "o World"
			expect(client).to be(:eof?)
		end
		
		it "peeks everything when requested bytes is too large" do
			server.write "Hello World"
			server.close
			
			expect(client).to receive(:sysread).twice
			
			expect(client.peek(400)).to be == "Hello World"
			expect(client.read_partial(400)).to be == "Hello World"
			expect(client).to be(:eof?)
		end
	end
	
	with "#read_exactly" do
		it "can read several bytes" do
			server.write "Hello World"
			server.close
			
			expect(client.read_exactly(4)).to be == "Hell"
		end
		
		it "can raise exception if io is eof" do
			server.close
			
			expect do
				client.read_exactly(4)
			end.to raise_exception(EOFError)
		end
		
		with "buffer parameter" do
			it "can read exactly into a provided buffer" do
				server.write "Hello World!"
				server.close
				
				buffer = String.new("existing content")
				result = client.read_exactly(4, buffer)
				
				# Should return the same buffer object
				expect(result).to be_equal(buffer)
				# Buffer should contain exactly the requested data
				expect(buffer).to be == "Hell"
				# Should have binary encoding
				expect(buffer.encoding).to be == Encoding::BINARY
			end
			
			it "clears existing buffer content before reading" do
				server.write "Hello World!"
				server.close
				
				buffer = String.new("old data")
				client.read_exactly(4, buffer)
				
				expect(buffer).to be == "Hell"
			end
			
			it "raises exception when not enough data available" do
				server.write "Hi"  # Only 2 bytes
				server.close
				
				buffer = String.new("content")
				
				expect do
					client.read_exactly(4, buffer)
				end.to raise_exception(EOFError, message: be =~ /Could not read enough data/)
				
				# Buffer should still contain the partial data that was read
				expect(buffer).to be == "Hi"
			end
			
			it "raises exception when stream is already at EOF" do
				server.close
				
				buffer = String.new("content")
				
				expect do
					client.read_exactly(4, buffer)
				end.to raise_exception(EOFError, message: be =~ /Stream finished before reading enough data/)
				
				# Buffer should be cleared even when exception is raised
				expect(buffer).to be == ""
			end
			
			it "works with zero-length reads" do
				buffer = String.new("content")
				result = client.read_exactly(0, buffer)
				
				expect(result).to be_equal(buffer)
				expect(buffer).to be == ""
				expect(buffer.encoding).to be == Encoding::BINARY
			end
			
			it "works with custom exception class" do
				server.write "Hi"  # Only 2 bytes
				server.close
				
				buffer = String.new("content")
				
				expect do
					client.read_exactly(4, buffer, exception: StandardError)
				end.to raise_exception(StandardError, message: be =~ /Could not read enough data/)
				
				expect(buffer).to be == "Hi"
			end
			
			it "works when exactly the right amount of data is available" do
				server.write "Hello"
				server.close
				
				buffer = String.new
				result = client.read_exactly(5, buffer)
				
				expect(result).to be_equal(buffer)
				expect(buffer).to be == "Hello"
				expect(buffer.bytesize).to be == 5
			end
			
			it "works with mix of buffer and non-buffer calls" do
				server.write "Hello World!"
				server.close
				
				# First call without buffer
				data1 = client.read_exactly(5)
				expect(data1).to be == "Hello"
				
				# Second call with buffer
				buffer = String.new("existing")
				result = client.read_exactly(1, buffer)
				expect(result).to be_equal(buffer)
				expect(buffer).to be == " "
				
				# Third call without buffer again
				data3 = client.read_exactly(6)
				expect(data3).to be == "World!"
			end
			
			it "reads across multiple buffer fills" do
				# Write more data than typical buffer to force multiple reads
				large_data = "A" * 1000 + "B" * 1000 + "C" * 1000
				server.write large_data
				server.close
				
				buffer = String.new
				result = client.read_exactly(2500, buffer)
				
				expect(result).to be_equal(buffer)
				expect(buffer.bytesize).to be == 2500
				expect(buffer).to be == large_data[0, 2500]
			end
		end
	end
	
	with "#read_until" do
		it "can read a line" do
			server.write("hello\nworld\n")
			server.close
			
			expect(client.read_until("\n")).to be == "hello"
			expect(client.read_until("\n")).to be == "world"
			expect(client.read_until("\n")).to be_nil
		end
		
		it "can read with a limit" do
			server.write("hello\nworld\n")
			server.close
			
			expect(client.read_until("\n", limit: 4)).to be_nil
			expect(client.read_until("\n", limit: 5)).to be_nil
			expect(client.read_until("\n", limit: 6)).to be == "hello"
			expect(client.read_until("\n", limit: nil)).to be == "world"
		end
		
		it "counts a multi-byte pattern which straddles the limit" do
			server.write("hello\r\nworld\r\n")
			server.close
			
			# The limit includes the pattern, so "hello\r\n" needs at least 7 bytes:
			expect(client.read_until("\r\n", limit: 6)).to be_nil
			expect(client.read_until("\r\n", limit: 7)).to be == "hello"
		end
		
		with "1-byte block size" do
			it "can read a line with a multi-byte pattern" do
				server.write("hello\nworld\n")
				server.close
				
				client.block_size = 1
				
				expect(client.read_until("\n")).to be == "hello"
				expect(client.read_until("\n")).to be == "world"
				expect(client.read_until("\n")).to be_nil
			end
		end
	end
	
	with "#gets" do
		it "can read a line" do
			server.write("hello\nworld\nremainder")
			server.close
			
			expect(client.gets).to be == "hello\n"
			expect(client.gets).to be == "world\n"
			expect(client.gets).to be == "remainder"
			expect(client.gets).to be_nil
		end
		
		it "can read with a limit" do
			server.write("hello\nworld\nremainder")
			server.close
			
			expect(client.gets(4)).to be == "hell"
			expect(client.gets(5)).to be == "o\n"
			expect(client.gets(6)).to be == "world\n"
			expect(client.gets).to be == "remainder"
		end
		
		# These match IO#gets: the result is never longer than the limit, even when a multi-byte separator straddles it.
		it "does not return a separator which straddles the limit" do
			server.write("abc\r\ndef\r\n")
			server.close
			
			expect(client.gets("\r\n", 4)).to be == "abc\r"
			expect(client.gets("\r\n", 4)).to be == "\ndef"
			expect(client.gets("\r\n", 4)).to be == "\r\n"
		end
		
		it "returns a separator which ends exactly at the limit" do
			server.write("abc\r\n")
			server.close
			
			expect(client.gets("\r\n", 5)).to be == "abc\r\n"
		end
		
		it "does not chomp a separator which straddles the limit" do
			server.write("abc\r\n")
			server.close
			
			expect(client.gets("\r\n", 4, chomp: true)).to be == "abc\r"
		end
		
		it "returns up to the limit as soon as it is buffered without a separator" do
			server.write("abcd")
			server.flush
			
			# The stream stays open, so this would block if the limit were not checked until more data arrived:
			client.io.timeout = 1
			
			expect(client.gets("\r\n", 4)).to be == "abcd"
		end
		
		it "treats a negative limit as no limit" do
			server.write("abcdef\r\n")
			server.close
			
			expect(client.gets("\r\n", -1)).to be == "abcdef\r\n"
		end
		
		with "1-byte block size" do
			it "does not return a separator which straddles the limit" do
				server.write("abc\r\ndef\r\n")
				server.close
				
				client.block_size = 1
				
				expect(client.gets("\r\n", 4)).to be == "abc\r"
				expect(client.gets("\r\n", 4)).to be == "\ndef"
				expect(client.gets("\r\n", 4)).to be == "\r\n"
			end
		end
	end
	
	with "#read_partial" do
		def before
			super
			
			string = "Hello World!"
			server.write(string * 2)
			server.close
		end
		
		it "should fill the buffer once" do
			expect(client).to receive(:sysread).once
			
			expect(client.read_partial(12)).to be == "Hello World!"
			expect(client.read_partial(12)).to be == "Hello World!"
		end
		
		it "with a normal partial_read" do
			expect(client.read_partial(1).encoding).to be == Encoding::BINARY
		end
		
		it "with a zero-length partial_read" do
			expect(client.read_partial(0).encoding).to be == Encoding::BINARY
		end
		
		with "buffer parameter" do
			it "can read_partial into a provided buffer" do
				buffer = String.new("existing content")
				result = client.read_partial(5, buffer)
				
				# Should return the same buffer object
				expect(result).to be_equal(buffer)
				# Buffer should contain the read data and have binary encoding
				expect(result).to be == "Hello"
				expect(result.encoding).to be == Encoding::BINARY
			end
			
			it "clears existing buffer content before reading" do
				buffer = String.new("old data")
				result = client.read_partial(5, buffer)
				
				expect(result).to be_equal(buffer)
				expect(result).to be == "Hello"
			end
			
			it "works with zero-length partial reads" do
				buffer = String.new("content")
				result = client.read_partial(0, buffer)
				
				expect(result).to be_equal(buffer)
				expect(result).to be == ""
				expect(result.encoding).to be == Encoding::BINARY
			end
			
			it "works when reading all available data" do
				buffer = String.new
				result = client.read_partial(nil, buffer)
				
				expect(result).to be_equal(buffer)
				expect(result).to be == "Hello World!Hello World!"
			end
			
			it "works with multiple partial reads using same buffer" do
				buffer = String.new
				
				# First partial read
				result1 = client.read_partial(6, buffer)
				expect(result1).to be_equal(buffer)
				expect(result1).to be == "Hello "
				
				# Second partial read reuses the same buffer
				result2 = client.read_partial(6, buffer)
				expect(result2).to be_equal(buffer)
				expect(result2).to be == "World!"
			end
			
			it "returns empty string when maxlen is 0 even at EOF" do
				# Read all data first
				client.read_partial(nil)
				
				buffer = String.new("content")
				result = client.read_partial(0, buffer)
				
				expect(result).to be_equal(buffer)
				expect(result).to be == ""
				expect(result.encoding).to be == Encoding::BINARY
			end
			
			it "works with mix of buffer and non-buffer calls" do
				# First call without buffer
				data1 = client.read_partial(6)
				expect(data1).to be == "Hello "
				
				# Second call with buffer
				buffer = String.new("existing")
				result = client.read_partial(6, buffer)
				expect(result).to be_equal(buffer)
				expect(result).to be == "World!"
				
				# Third call without buffer again
				data3 = client.read_partial(6)
				expect(data3).to be == "Hello "
			end
		end
	end
	
	with "#write" do
		it "should read one line" do
			expect(server).to receive(:syswrite)
			
			server.puts "Hello World"
			server.flush
			
			expect(client.gets).to be == "Hello World\n"
		end
		
		it "times out when writing" do
			server.io.timeout = 0.001
			
			expect do
				while true
					server.write("Hello World")
				end
			end.to raise_exception(::IO::TimeoutError)
		end
	end
	
	with "#<<" do
		it "should append string and return self for method chaining" do
			result = server << "Hello"
			expect(result).to be_equal(server)
			
			server << " " << "World!"
			server.flush
			
			expect(client.read(12)).to be == "Hello World!"
		end
		
		it "should write data without explicit flush" do
			server.minimum_write_size = 5
			
			expect(server).to receive(:syswrite).once
			
			server << "Hello"
			
			expect(client.read(5)).to be == "Hello"
		end
		
		it "should buffer data when below minimum write size" do
			server.minimum_write_size = 10
			
			expect(server).not.to receive(:syswrite)
			
			server << "Hi"
			# Data should still be in buffer, not flushed
		end
	end
	
	with "#flush" do
		it "should not call write if write buffer is empty" do
			expect(server).not.to receive(:syswrite)
			
			server.flush
		end
		
		it "should flush underlying data when it exceeds block size" do
			expect(server).to receive(:syswrite).once
			
			server.minimum_write_size = 8
			
			8.times do
				server.write("!")
			end
		end
	end
	
	with "#eof?" do
		it "should return true when there is no data available" do
			server.close
			expect(client.eof?).to be_truthy
		end
		
		it "should return false when there is data available" do
			server.write "Hello, World!"
			server.flush
			
			expect(client.eof?).to be_falsey
		end
	end
	
	with "#eof!" do
		it "should immediately raise EOFError" do
			expect do
				client.eof!
			end.to raise_exception(EOFError)
			
			expect(client).to be(:eof?)
		end
	end
	
	with "#readable?" do
		it "should return true when the stream might be open" do
			expect(client.readable?).to be_truthy
		end
		
		it "should return true when there is data available" do
			server.write "Hello, World!"
			server.flush
			
			expect(client.readable?).to be_truthy
		end
		
		it "should return false when the stream is known to be closed" do
			expect(client.readable?).to be_truthy
			server.close
			
			client.read
			expect(client.readable?).to be_falsey
		end
	end
	
	with "#close_write" do
		it "can close the write side of the stream" do
			server.write("Hello World!")
			
			# We are finished writing the request:
			server.close_write
			
			expect(client.read).to be == "Hello World!"
			expect(client.eof?).to be_truthy
		end
	end
	
	with "#close" do
		it "should close the stream" do
			server.close
			expect(client.read).to be == ""
			
			expect(server.closed?).to be_truthy
			expect(client.closed?).to be_falsey
		end
		
		it "server should be idempotent" do
			server.close
			server.close
			
			expect(server.closed?).to be_truthy
			expect(client.closed?).to be_falsey
		end
		
		it "client be idempotent" do
			client.close
			client.close
			
			expect(client.closed?).to be_truthy
			expect(server.closed?).to be_falsey
		end
		
		it "should ignore write failures on close" do
			server.write(".")
			
			# Close the underlying IO for whatever reason:
			server.io.close
			
			# This should not raise an exception:
			server.close
			
			expect(server).to be(:closed?)
		end
		
		it "can't read after closing" do
			client.close
			
			expect do
				client.read
			end.to raise_exception(::IOError)
		end
		
		it "can't write after closing" do
			server.close
			
			expect do
				server.write("Hello World")
				server.flush
			end.to raise_exception(::IOError)
		end
		
		it "can close while reading from a different thread" do
			reader = Thread.new do
				Thread.current.report_on_exception = false
				
				client.read
			end
			
			# Wait for the thread to start reading:
			Thread.pass until reader.backtrace(0, 1).find{|line| line.include?("wait_readable")}
			
			client.close
			
			expect do
				reader.join
			end.to raise_exception(::IOError)
		end
	end
	
	with "#drain_write_buffer" do
		include Sus::Fixtures::Async::ReactorContext
		
		let(:buffer_size) {1024*6}
		
		it "can interleave calls to flush" do
			writers = 2.times.map do |i|
				reactor.async do
					buffer = i.to_s * buffer_size
					128.times do
						server.write(buffer)
						server.flush
					end
				end
			end
			
			reader = reactor.async do
				while data = client.read(buffer_size)
					expect(data).to be == (data[0] * buffer_size)
				end
			end
			
			writers.each(&:wait)
			server.close
			
			reader.wait
		end
		
		it "handles write failures" do
			client.close
			
			task = reactor.async do
				# We do this as triggering EPIPE may require us to flush the network buffers:
				100.times do
					server.write("Hello World" * 1024)
					server.flush
				end
			rescue Errno::EPIPE => error
				error
			rescue Errno::ECONNRESET => error
				# OpenSSL sockets may raise ECONNRESET instead of EPIPE because they may try to read when writing:
				error
			end
			
			expect(task.wait).to be_a(Errno::EPIPE).or be_a(Errno::ECONNRESET)
			
			write_buffer = server.instance_variable_get(:@write_buffer)
			expect(write_buffer).to be(:empty?)
		end
	end
	
	with "#discard_until" do
		it "can discard data until pattern" do
			server.write("hello\nworld\ntest")
			server.close
			
			# Discard until "\n" - should return chunk ending with the pattern
			chunk = client.discard_until("\n")
			expect(chunk).not.to be_nil
			expect(chunk).to be(:end_with?, "\n")
			# Read the remaining data to verify it starts with "world"
			expect(client.read(5)).to be == "world"
			
			# Discard until "t" - should return chunk ending with the pattern  
			chunk = client.discard_until("t")
			expect(chunk).not.to be_nil
			expect(chunk).to be(:end_with?, "t")
			# Read remaining data
			expect(client.read).to be == "est"
		end
		
		it "returns nil when pattern not found and discards all data" do
			server.write("hello world")
			server.close
			
			expect(client.discard_until("\n")).to be_nil
			# Data should still be available since pattern was not found
			expect(client.read).to be == "hello world"
		end
		
		it "can discard with a limit" do
			server.write("hello\nworld\n")
			server.close
			
			# Use peek to verify initial buffer state
			expect(client.peek).to be == "hello\nworld\n"
			
			# Limit too small to find pattern - discards up to limit
			expect(client.discard_until("\n", limit: 4)).to be_nil
			
			# Use peek to verify that 4 bytes were discarded
			expect(client.peek).to be == "o\nworld\n"
			
			# After discarding 4 bytes, should find pattern in remaining data
			chunk = client.discard_until("\n", limit: 5)
			expect(chunk).not.to be_nil
			expect(chunk).to be(:end_with?, "\n")
			
			# Use peek to verify final buffer state
			expect(client.peek).to be == "world\n"
			expect(client.read).to be == "world\n"
		end
		
		it "counts a multi-byte pattern which straddles the limit" do
			server.write("abc\r\ndef")
			server.close
			
			# The limit includes the pattern, so "abc\r\n" needs at least 5 bytes; with 4, only 4 bytes are discarded:
			expect(client.discard_until("\r\n", limit: 4)).to be_nil
			expect(client.peek).to be == "\ndef"
		end
		
		it "handles patterns spanning buffer boundaries" do
			# Use a small block size to force the pattern to span boundaries
			client.block_size = 3
			
			server.write("ab")
			server.flush
			server.write("cdef")
			server.close
			
			# Pattern "cd" spans the boundary between "ab" and "cdef"
			chunk = client.discard_until("cd")
			expect(chunk).not.to be_nil
			expect(chunk).to be(:end_with?, "cd")
			expect(client.read).to be == "ef"
		end
		
		it "handles large patterns efficiently" do
			large_pattern = "X" * 20  # Trigger sliding window logic
			server.write("some data before")
			server.write(large_pattern)
			server.write("some data after")
			server.close
			
			chunk = client.discard_until(large_pattern)
			expect(chunk).not.to be_nil
			expect(chunk).to be(:end_with?, large_pattern)
			expect(client.read).to be == "some data after"
		end
		
		with "1-byte block size" do
			it "can discard data with a multi-byte pattern" do
				server.write("hello\nworld\n")
				server.close
				
				client.block_size = 1
				
				chunk1 = client.discard_until("\n")
				expect(chunk1).not.to be_nil
				expect(chunk1).to be(:end_with?, "\n")
				
				chunk2 = client.discard_until("\n")
				expect(chunk2).not.to be_nil
				expect(chunk2).to be(:end_with?, "\n")
				
				expect(client.discard_until("\n")).to be_nil
			end
		end
	end
end

ABidirectionalStream = Sus::Shared("a bidirectional stream") do
	with "#close_write" do
		it "can close the write side of the stream" do
			server.write("Hello World!")
			server.close_write
			
			expect(client.read).to be == "Hello World!"
			expect(client.eof?).to be_truthy
			
			client.write("Goodbye World!")
			client.close_write
			
			expect(server.read).to be == "Goodbye World!"
			expect(server.eof?).to be_truthy
		end
	end
	
	with "reading while writing" do
		include Sus::Fixtures::Async::ReactorContext
		
		def timeout
			10
		end
		
		# Write `size` bytes to `stream` in chunks, while concurrently reading `size` bytes from it.
		def transfer(stream, size, chunk_size: 1024*64)
			writer = Async do
				chunk = "x" * chunk_size
				written = 0
				
				while written < size
					stream.write(chunk)
					written += chunk.bytesize
				end
				
				stream.flush
			end
			
			received = 0
			
			while received < size
				received += stream.read_partial.bytesize
			end
			
			writer.wait
			
			return received
		end
		
		it "can transfer a large amount of data in both directions at once" do
			chunk_size = 1024*100
			size = chunk_size * 320
			
			tasks = [client, server].map do |stream|
				# Some writes drain the buffer, and others leave it partly full for a read to flush:
				stream.minimum_write_size = 1024*256
				
				Async {transfer(stream, size, chunk_size: chunk_size)}
			end
			
			expect(tasks.map(&:wait)).to be == [size, size]
		end
		
		it "flushes buffered output before reading" do
			client.write("ping")
			
			responder = Async do
				expect(server.read(4)).to be == "ping"
				server.write("pong")
				server.flush
			end
			
			# Nothing else flushes the client, so this would wait forever unless the read flushed "ping":
			expect(client.read(4)).to be == "pong"
			
			responder.wait
		end
		
		it "can read while another task's write is blocked" do
			writing = client.instance_variable_get(:@writing)
			
			# Write more than the transport can buffer, so the write blocks until the server reads:
			writer = Async do
				client.write("x" * 1024*1024*64, flush: true)
			end
			
			# The writer is blocked in `drain`, holding the write lock:
			expect(writer).to be(:running?)
			expect(writing).to be(:locked?)
			
			server.write("Hello World!")
			server.flush
			
			expect(client.read(12)).to be == "Hello World!"
			expect(writing).to be(:locked?)
		ensure
			writer&.stop
		end
		
		it "does not flush a later write early after reading while a flush was blocked" do
			size = 1024*1024*64
			client.minimum_write_size = size * 2
			client.write("x" * size)
			
			# Flush more than the transport can buffer, so the flush blocks until the server reads:
			writer = Async{client.flush}
			expect(client.instance_variable_get(:@writing)).to be(:locked?)
			
			server.write("Hello World!")
			server.flush
			
			# The read asks the blocked flush to flush for it:
			expect(client.read(12)).to be == "Hello World!"
			
			expect(server.read(size).bytesize).to be == size
			writer.wait
			
			# That request was satisfied by the flush, so this small write stays buffered:
			client.write("Hello")
			expect(client.instance_variable_get(:@write_buffer)).to be == "Hello"
		ensure
			writer&.stop
		end
		
		it "clears a flush request made while draining, as the drain sends the requester's data" do
			client.write("Hello")
			
			# A reader asks for a flush while the buffer is being drained:
			client.instance_variable_set(:@flush_pending, true)
			client.send(:drain, client.instance_variable_get(:@write_buffer))
			
			expect(client.instance_variable_get(:@flush_pending)).to be == false
			expect(server.read(5)).to be == "Hello"
		end
		
		it "does not leave the write lock held if interrupted when flushing for a read" do
			interrupt = Class.new(StandardError)
			
			# Deliver an interrupt as soon as the lock is taken, as `Thread#raise` or `Timeout.timeout` could:
			writing = Class.new(Thread::Mutex) do
				define_method(:try_lock) do
					super().tap{|locked| Thread.current.raise(interrupt) if locked}
				end
			end.new
			
			client.instance_variable_set(:@writing, writing)
			client.write("Hello")
			
			expect{client.read(5)}.to raise_exception(interrupt)
			expect(writing).not.to be(:locked?)
			
			# The buffered data is still sent by the next flush:
			client.instance_variable_set(:@writing, Thread::Mutex.new)
			client.flush
			expect(server.read(5)).to be == "Hello"
		end
	end
	
	with "reading while another thread writes" do
		let(:gate) {Thread::Queue.new}
		
		# A string which can't be appended until the gate opens, so a thread writing it holds the write lock without draining, as if it had been descheduled there. Optionally, appending it then fails.
		def gated_string(value, error = nil)
			gate = self.gate
			
			Class.new(String) do
				define_method(:encoding) do
					gate.pop
					raise error if error
					
					super()
				end
			end.new(value)
		end
		
		def eventually
			500.times do
				return true if yield
				sleep(0.01)
			end
			
			return false
		end
		
		# Buffer a request, start another thread writing `string`, and read the response while that thread holds the write lock.
		def request_while_writing(string)
			client.write("ping")
			
			writer = Thread.new do
				Thread.current.report_on_exception = false
				client.write(string)
			end
			
			expect(eventually{client.instance_variable_get(:@writing).locked?}).to be == true
			
			responder = Thread.new do
				request = server.read(4)
				server.write("pong")
				server.flush
				
				request
			end
			
			reader = Thread.new{client.read(4)}
			
			# The read can't flush while the writer holds the lock, so it asks the writer to flush for it:
			expect(eventually{client.instance_variable_get(:@flush_pending)}).to be == true
			
			# The writer's write is smaller than the minimum write size, so it wouldn't flush otherwise:
			gate.push(true)
			
			expect(reader.join(5)&.value).to be == "pong"
			expect(responder.join(5)&.value).to be == "ping"
			
			return writer
		ensure
			gate.push(true)
			reader&.kill
			responder&.kill
		end
		
		it "flushes buffered output which another thread is not going to flush" do
			writer = request_while_writing(gated_string("!"))
			
			expect(writer.join(5)&.value).to be == 1
		end
		
		it "flushes buffered output if another thread's write fails" do
			writer = request_while_writing(gated_string("!", ArgumentError))
			
			expect{writer.join(5)}.to raise_exception(ArgumentError)
		end
		
		it "raises the writer's own error if flushing for the reader also fails" do
			client.write("ping")
			
			writer = Thread.new do
				Thread.current.report_on_exception = false
				client.write(gated_string("!", ArgumentError))
			end
			
			expect(eventually{client.instance_variable_get(:@writing).locked?}).to be == true
			
			reader = Thread.new do
				Thread.current.report_on_exception = false
				client.read(4)
			end
			
			expect(eventually{client.instance_variable_get(:@flush_pending)}).to be == true
			
			# Flushing "ping" for the reader now fails too:
			client.define_singleton_method(:syswrite) do |buffer|
				raise Errno::EPIPE
			end
			
			gate.push(true)
			
			expect{writer.join(5)}.to raise_exception(ArgumentError)
		ensure
			gate.push(true)
			reader&.kill
		end
	end
end

ASocketStream = Sus::Shared("a socket stream") do
	with "#read" do
		it "should raise ConnectionResetError when connection is abruptly closed" do
			linger = [1, 0].pack("ii")
			io = server.io.to_io
			io.setsockopt(Socket::SOL_SOCKET, Socket::SO_LINGER, linger)
			io.close
			
			expect do
				client.read(4)
			end.to raise_exception(IO::Stream::ConnectionResetError)
		end
	end
end

describe "IO.pipe" do
	let(:pipe) {IO.pipe}
	let(:client) {IO::Stream::Buffered.wrap(pipe[0])}
	let(:server) {IO::Stream::Buffered.wrap(pipe[1])}
	
	def after(error = nil)
		pipe.each(&:close)
		super
	end
	
	it_behaves_like AUnidirectionalStream
	
	it "can close the writing end of the stream" do
		server.write("Oh yes!")
		server.close_write
		
		expect do
			client.write("Oh no!")
			client.flush
		end.to raise_exception(IOError, message: be =~ /not opened for writing/)
	end
	
	it "can close the reading end of the stream" do
		client.close_read
		
		expect do
			client.read
		end.to raise_exception(IOError, message: be =~ /closed stream/)
	end
end

describe "Socket.pair" do
	let(:sockets) {Socket.pair(:UNIX, :STREAM)}
	let(:client) {IO::Stream::Buffered.wrap(sockets[0])}
	let(:server) {IO::Stream::Buffered.wrap(sockets[1])}
	
	def after(error = nil)
		sockets.each(&:close)
		super
	end
	
	it_behaves_like AUnidirectionalStream
	it_behaves_like ABidirectionalStream
end

describe TCPSocket do
	include Sus::Fixtures::Async::ReactorContext
	
	before do
		server = TCPServer.new("localhost", 0)
		port = server.addr[1]
		
		@sockets = [
			TCPSocket.new("localhost", port),
			server.accept
		]
		
		@client = IO::Stream::Buffered.wrap(@sockets[0])
		@server = IO::Stream::Buffered.wrap(@sockets[1])
	end
	
	after do
		@sockets.each(&:close)
	end
	
	attr :client
	attr :server
	
	it_behaves_like AUnidirectionalStream
	it_behaves_like ABidirectionalStream
	it_behaves_like ASocketStream
end

describe OpenSSL::SSL::SSLSocket do
	include Sus::Fixtures::Async::ReactorContext
	include Sus::Fixtures::OpenSSL::VerifiedCertificateContext
	include Sus::Fixtures::OpenSSL::ValidCertificateContext
	
	before do
		server = TCPServer.new("localhost", 0)
		port = server.addr[1]
		
		@sockets = [
			TCPSocket.new("localhost", port),
			server.accept
		]
		
		client = OpenSSL::SSL::SSLSocket.new(@sockets[0], client_context)
		server = OpenSSL::SSL::SSLSocket.new(@sockets[1], server_context)
		
		client.sync_close = true
		server.sync_close = true
		
		[
			Async{server.accept},
			Async{client.connect}
		].each(&:wait)
		
		@client = IO::Stream::Buffered.wrap(client)
		@server = IO::Stream::Buffered.wrap(server)
	end
	
	after do
		@sockets.each(&:close)
	end
	
	attr :client
	attr :server
	
	it_behaves_like AUnidirectionalStream
	it_behaves_like ABidirectionalStream
end
