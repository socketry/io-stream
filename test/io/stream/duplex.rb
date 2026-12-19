# frozen_string_literal: true

# Released under the MIT License.
# Copyright, 2026, by Samuel Williams.

require "io/stream"

describe IO::Stream::Duplex do
	def make_pipes
		server_input, client_output = IO.pipe
		client_input, server_output = IO.pipe
		
		{
			server_input: server_input,
			server_output: server_output,
			client_input: client_input,
			client_output: client_output,
		}
	end
	
	with ".new" do
		it "wraps distinct input and output streams" do
			pipes = make_pipes
			
			begin
				stream = subject.new(pipes[:client_input], pipes[:client_output])
				
				expect(stream.input).to be_equal(pipes[:client_input])
				expect(stream.output).to be_equal(pipes[:client_output])
				expect(stream.input).not.to be_equal(stream.output)
			ensure
				pipes.each_value(&:close)
			end
		end
	end
	
	with "::Duplex" do
		it "wraps a single duplex IO directly" do
			io = StringIO.new
			
			stream = IO::Stream::Duplex(io)
			
			expect(stream).to be_a(IO::Stream::Buffered)
			expect(stream.io).to be_equal(io)
		end
		
		it "returns a buffered stream wrapping a duplex IO" do
			pipes = make_pipes
			
			begin
				stream = IO::Stream::Duplex(pipes[:client_input], pipes[:client_output])
				
				expect(stream).to be_a(IO::Stream::Buffered)
				expect(stream.io).to be_a(subject)
				expect(stream.io.input).to be_equal(pipes[:client_input])
				expect(stream.io.output).to be_equal(pipes[:client_output])
			ensure
				stream&.close
				pipes.each_value.each do |io|
					io.close unless io.closed?
				end
			end
		end
	end
	
	with "#read and #write" do
		it "reads from input and writes to output" do
			pipes = make_pipes
			
			begin
				stream = IO::Stream::Duplex(pipes[:client_input], pipes[:client_output])
				
				stream.write("hello")
				stream.flush
				
				expect(pipes[:server_input].read(5)).to be == "hello"
				
				pipes[:server_output].write("world")
				pipes[:server_output].close
				
				expect(stream.read(5)).to be == "world"
			ensure
				stream&.close rescue nil
				pipes.each_value.each do |io|
					io.close unless io.closed?
				end
			end
		end
		
	end
	
	with "#close_write" do
		it "closes only the write side" do
			pipes = make_pipes
			
			begin
				stream = IO::Stream::Duplex(pipes[:client_input], pipes[:client_output])
				
				stream.write("hello")
				stream.close_write
				
				expect(pipes[:server_input].read).to be == "hello"
				expect(pipes[:client_input]).not.to be(:closed?)
			ensure
				stream.close_read rescue nil
				pipes.each_value.each do |io|
					io.close unless io.closed?
				end
			end
		end
	end
	
	with "#close" do
		it "closes both sides when input and output are distinct" do
			pipes = make_pipes
			
			begin
				stream = IO::Stream::Duplex(pipes[:client_input], pipes[:client_output])
				stream.close
				
				expect(stream).to be(:closed?)
				expect(pipes[:client_input]).to be(:closed?)
				expect(pipes[:client_output]).to be(:closed?)
			ensure
				pipes.each_value.each do |io|
					io.close unless io.closed?
				end
			end
		end
	end
	
	# An endpoint which can only be closed as a whole, unlike an IO which also has `close_read` and `close_write`:
	class Endpoint
		def initialize
			@closed = false
		end
		
		def close
			@closed = true
		end
		
		def closed?
			@closed
		end
	end
	
	with "#to_io" do
		it "returns the input endpoint" do
			pipes = make_pipes
			
			begin
				stream = subject.new(pipes[:client_input], pipes[:client_output])
				
				expect(stream.to_io).to be_equal(pipes[:client_input])
			ensure
				pipes.each_value(&:close)
			end
		end
	end
	
	with "endpoints without close_read and close_write" do
		it "closes the input endpoint for close_read" do
			input, output = Endpoint.new, Endpoint.new
			stream = subject.new(input, output)
			
			stream.close_read
			
			expect(input).to be(:closed?)
			expect(output).not.to be(:closed?)
		end
		
		it "closes the output endpoint for close_write" do
			input, output = Endpoint.new, Endpoint.new
			stream = subject.new(input, output)
			
			stream.close_write
			
			expect(output).to be(:closed?)
			expect(input).not.to be(:closed?)
		end
	end
	
	with "#readable?" do
		it "delegates to the input endpoint" do
			pipes = make_pipes
			
			begin
				stream = subject.new(pipes[:client_input], pipes[:client_output])
				
				expect(stream.readable?).to be == pipes[:client_input].readable?
			ensure
				pipes.each_value(&:close)
			end
		end
	end
	
	with "#wait_readable and #wait_writable" do
		it "waits on the corresponding endpoint" do
			pipes = make_pipes
			
			begin
				stream = subject.new(pipes[:client_input], pipes[:client_output])
				
				pipes[:server_output].write("x")
				
				expect(stream.wait_readable(1)).to be_truthy
				expect(stream.wait_writable(1)).to be_truthy
			ensure
				pipes.each_value(&:close)
			end
		end
	end
end
