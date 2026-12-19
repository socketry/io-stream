# frozen_string_literal: true

# Released under the MIT License.
# Copyright, 2026, by Samuel Williams.

require "io/stream/buffered"

describe IO::Stream::Readable do
	let(:pipe) {IO.pipe}
	let(:client) {IO::Stream::Buffered.wrap(pipe[0])}
	let(:server) {pipe[1]}
	
	def after(error = nil)
		pipe.each(&:close)
		super
	end
	
	with ".async_safe?" do
		it "reports the concurrency guard for read methods" do
			expect(IO::Stream::Readable.async_safe?(:read)).to be_truthy
			expect(IO::Stream::Readable.async_safe?(:write)).to be == false
		end
		
		it "combines read and write methods for a generic stream" do
			expect(IO::Stream::Generic.async_safe?(:read)).to be == IO::Stream::Readable.async_safe?(:read)
			expect(IO::Stream::Generic.async_safe?(:write)).to be == IO::Stream::Writable.async_safe?(:write)
			expect(IO::Stream::Generic.async_safe?(:unknown)).to be == false
		end
	end
	
	with "#block_size" do
		it "returns the minimum read size" do
			client.block_size = 123
			
			expect(client.block_size).to be == 123
		end
	end
	
	with "#readpartial" do
		it "raises EOFError at the end of the stream" do
			server.close
			
			expect{client.readpartial(10)}.to raise_exception(EOFError)
		end
	end
	
	with "#read_until" do
		it "returns nil when the limit is reached without finding the pattern" do
			server.write("helloworld")
			server.close
			
			expect(client.read_until("\n", limit: 4)).to be_nil
		end
	end
	
	with "#peek_partial" do
		it "returns nil at the end of the stream" do
			server.close
			
			expect(client.read).to be == ""
			expect(client.peek_partial(10)).to be_nil
		end
	end
	
	with "#gets" do
		it "returns up to the limit when there is no separator" do
			server.write("abcdef")
			server.close
			
			expect(client.gets("\n", 4)).to be == "abcd"
			expect(client.gets("\n", 4)).to be == "ef"
		end
	end
	
	with "#readable?" do
		it "is readable while data is buffered" do
			server.write("Hello")
			server.close
			
			expect(client.peek(1)).to be == "H"
			expect(client).to be(:readable?)
		end
	end
end
