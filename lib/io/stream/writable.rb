# frozen_string_literal: true

# Released under the MIT License.
# Copyright, 2025, by Samuel Williams.

require_relative "readable"

module IO::Stream
	# The minimum write size before flushing. Defaults to 64KB.
	MINIMUM_WRITE_SIZE = ENV.fetch("IO_STREAM_MINIMUM_WRITE_SIZE", BLOCK_SIZE).to_i
	
	# A module providing writable stream functionality.
	#
	# You must implement the `syswrite` method to write data to the underlying IO.
	module Writable
		ASYNC_SAFE = {
			write: true,
			puts: true,
			flush: true,
			# These take `@writing` themselves, or only try to, and may be called concurrently with reads and writes:
			synchronize_writing: true,
			flush_unless_writing: true,
			flush_pending: true,
			# These are only called while holding `@writing`, so only one task is ever writing to the underlying IO:
			drain: :writable,
			syswrite: :writable,
		}.freeze
		
		# Check if a method is async-safe.
		#
		# @parameter method [Symbol] The method name to check.
		# @returns [Symbol | Boolean] The concurrency guard for the given method.
		def self.async_safe?(method)
			ASYNC_SAFE.fetch(method, false)
		end
		
		# Initialize writable stream functionality.
		# @parameter minimum_write_size [Integer] The minimum buffer size before flushing.
		def initialize(minimum_write_size: MINIMUM_WRITE_SIZE, **, &block)
			@writing = ::Thread::Mutex.new
			@write_buffer = StringBuffer.new
			@minimum_write_size = minimum_write_size
			
			# Set by a reader which wanted to flush while `@writing` was held:
			@flush_pending = false
			
			super(**, &block) if defined?(super)
		end
		
		attr_accessor :minimum_write_size
		
		# Flushes buffered data to the stream.
		def flush
			return if @write_buffer.empty?
			
			synchronize_writing do
				self.drain(@write_buffer)
			end
		end
		
		# Writes `string` to the buffer. When the buffer is full or #sync is true the
		# buffer is flushed to the underlying `io`.
		# @parameter string [String] the string to write to the buffer.
		# @returns [Integer] the number of bytes appended to the buffer.
		def write(string, flush: false)
			synchronize_writing do
				@write_buffer << string
				
				flush |= (@write_buffer.bytesize >= @minimum_write_size)
				
				if flush
					self.drain(@write_buffer)
				end
			end
			
			return string.bytesize
		end
		
		# Appends `string` to the buffer and returns self for method chaining.
		# @parameter string [String] the string to write to the stream.
		def <<(string)
			write(string)
			
			return self
		end
		
		# Write arguments to the stream followed by a separator and flush immediately.
		# @parameter arguments [Array] The arguments to write to the stream.
		# @parameter separator [String] The separator to append after each argument.
		def puts(*arguments, separator: $/)
			return if arguments.empty?
			
			synchronize_writing do
				arguments.each do |argument|
					@write_buffer << argument << separator
				end
				
				self.drain(@write_buffer)
			end
		end
		
		# Close the write end of the stream by flushing any remaining data.
		def close_write
			flush
		end
		
		# Hold `@writing` while yielding, and then flush the buffer if a reader asked for that while we held it, even if we failed.
		private def synchronize_writing(&)
			@writing.synchronize(&)
		rescue Exception => error # rubocop:disable Lint/RescueException
			raise
		ensure
			if @flush_pending
				if error
					# Flush for the reader, but don't replace our own error with a failure to do so. The reader's data is lost with ours, as when a drain fails:
					begin
						flush_pending
					rescue StandardError
						# Ignored, as we are already raising.
					end
				else
					flush_pending
				end
			end
		end
		
		# Flush buffered data to the stream, without waiting for a write in progress.
		#
		# A writer blocked in {drain} holds `@writing`, and waiting for it here would stop this stream reading while its own write is blocked, and deadlock a peer doing the same. So if `@writing` is held, ask its holder to flush instead: {drain} sends the whole buffer and clears the request, and {synchronize_writing} checks for a request after releasing the lock, in case its holder was appending rather than draining.
		private def flush_unless_writing
			return if @write_buffer.empty?
			
			@flush_pending = true
			flush_pending
		end
		
		# Flush the buffer if a flush is pending, unless `@writing` is held, in which case its holder will flush it after releasing it.
		private def flush_pending
			while @flush_pending
				locked = false
				
				begin
					# Defer interrupts until `locked` is set, so one can't leave the lock held:
					Thread.handle_interrupt(Object => :never) do
						locked = @writing.try_lock
					end
					
					return unless locked
					
					@flush_pending = false
					self.drain(@write_buffer) unless @write_buffer.empty?
				ensure
					@writing.unlock if locked
				end
			end
		end
		
		private def drain(buffer)
			begin
				syswrite(buffer)
			ensure
				# If the write operation fails, we still need to clear this buffer, and the data is essentially lost.
				buffer.clear
				
				# Anyone who asked for a flush while we held `@writing` had their data in this buffer:
				@flush_pending = false
			end
		end
	end
end
