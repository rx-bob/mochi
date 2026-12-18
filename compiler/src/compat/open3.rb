# typed: ignore
# frozen_string_literal: true

# Pure-Ruby Open3.capture3 shim matching the subset used by Mochi's Ruby compiler
# (`mrbc_compiler.rb`, `capacity_artifact_builder.rb`, `project_typechecker.rb`).
# Under Spinel native builds (E6.S1), `capture3` delegates to `posix_capture3`
# wired to `spinel/compat_rt.c`.
module Open3
  if RUBY_ENGINE == "spinel"
    module SpinelBridge
      ffi_func :mochi_cmd_new, [], :ptr
      ffi_func :mochi_cmd_push, [:ptr, :str], :int
      ffi_func :mochi_cmd_free, [:ptr], :void
      ffi_func :mochi_posix_capture3_cmd, [:ptr, :str], :ptr
      ffi_func :mochi_capture3_stdout, [:ptr], :str
      ffi_func :mochi_capture3_stderr, [:ptr], :str
      ffi_func :mochi_capture3_exitstatus, [:ptr], :int
      ffi_func :mochi_capture3_raw_status, [:ptr], :int
      ffi_func :mochi_capture3_errno, [:ptr], :int
      ffi_func :mochi_capture3_free, [:ptr], :void
      ffi_func :mochi_compat_last_errno, [], :int
      ffi_func :mochi_compat_strerror, [:int], :str
    end

    def self.posix_capture3(cmd, chdir = nil)
      args = cmd.map(&:to_s)
      if args.length == 1 && args[0].match?(/[\s*?{}\[\]<>()~&|\\$;'`"\n#=%]/)
        args = ["/bin/sh", "-c", args[0]]
      end

      cmd_ptr = SpinelBridge.mochi_cmd_new
      if cmd_ptr.nil?
        err_no = SpinelBridge.mochi_compat_last_errno
        err_no = 12 if err_no == 0
        raise SystemCallError.new(SpinelBridge.mochi_compat_strerror(err_no), err_no)
      end

      res_ptr = nil
      begin
        args.each do |arg|
          if SpinelBridge.mochi_cmd_push(cmd_ptr, arg) != 0
            err_no = SpinelBridge.mochi_compat_last_errno
            err_no = 12 if err_no == 0
            raise SystemCallError.new(SpinelBridge.mochi_compat_strerror(err_no), err_no)
          end
        end

        chdir_arg = chdir.nil? ? "" : chdir.to_s
        res_ptr = SpinelBridge.mochi_posix_capture3_cmd(cmd_ptr, chdir_arg)
        if res_ptr.nil?
          err_no = SpinelBridge.mochi_compat_last_errno
          err_no = 12 if err_no == 0
          raise SystemCallError.new(SpinelBridge.mochi_compat_strerror(err_no), err_no)
        end

        err_no = SpinelBridge.mochi_capture3_errno(res_ptr)
        if err_no != 0
          msg = "#{SpinelBridge.mochi_compat_strerror(err_no)} - #{args[0]}"
          raise SystemCallError.new(msg, err_no)
        end

        stdout = SpinelBridge.mochi_capture3_stdout(res_ptr)
        stderr = SpinelBridge.mochi_capture3_stderr(res_ptr)
        exitstatus = SpinelBridge.mochi_capture3_exitstatus(res_ptr)
        raw_status = SpinelBridge.mochi_capture3_raw_status(res_ptr)
        [stdout, stderr, exitstatus, raw_status]
      ensure
        SpinelBridge.mochi_capture3_free(res_ptr) unless res_ptr.nil?
        SpinelBridge.mochi_cmd_free(cmd_ptr)
      end
    end
    private_class_method :posix_capture3
  end

  class ProcessStatus
    attr_reader :exitstatus

    def initialize(exitstatus, raw_status = nil)
      @exitstatus = exitstatus
      @raw_status = raw_status.nil? ? (exitstatus << 8) : raw_status
    end

    def success?
      @exitstatus == 0
    end

    def to_i
      @raw_status
    end
  end

  @temp_seq = 0

  def self.capture3(*cmd, chdir: nil, stdin_data: nil)
    env = cmd.first.is_a?(Hash) ? cmd.shift : nil
    raise ArgumentError, "Open3.capture3 requires a command" if cmd.empty?

    if (RUBY_ENGINE == "spinel" || respond_to?(:posix_capture3, true)) && env.nil? && stdin_data.nil?
      stdout, stderr, exitstatus, raw_status = posix_capture3(cmd, chdir)
      return [stdout, stderr, ProcessStatus.new(exitstatus, raw_status)]
    end

    capture3_via_spawn(env, cmd, chdir: chdir, stdin_data: stdin_data)
  end

  def self.capture3_via_spawn(env, cmd, chdir: nil, stdin_data: nil)
    out_path, out_file = open_temp_file("out")
    err_path, err_file = open_temp_file("err")
    in_path = nil
    in_file = nil

    if stdin_data
      in_path, in_file = open_temp_file("in")
      in_file.write(stdin_data)
      in_file.flush
      in_file.rewind
    end

    spawn_opts = { out: out_file, err: err_file }
    spawn_opts[:in] = in_file if in_file
    spawn_opts[:chdir] = chdir unless chdir.nil?

    pid = if env
            Process.spawn(env, *cmd, **spawn_opts)
          else
            Process.spawn(*cmd, **spawn_opts)
          end
    _waited_pid, native_status = Process.waitpid2(pid)

    out_file.close
    err_file.close
    stdout = File.read(out_path)
    stderr = File.read(err_path)

    exitstatus = native_status.exitstatus
    if exitstatus.nil?
      sig = native_status.termsig
      exitstatus = sig ? (128 + sig) : 1
    end

    [stdout, stderr, ProcessStatus.new(exitstatus, native_status.to_i)]
  ensure
    out_file&.close unless out_file&.closed?
    err_file&.close unless err_file&.closed?
    in_file&.close unless in_file&.closed?
    File.delete(out_path) if out_path && File.exist?(out_path)
    File.delete(err_path) if err_path && File.exist?(err_path)
    File.delete(in_path) if in_path && File.exist?(in_path)
  end
  private_class_method :capture3_via_spawn

  def self.open_temp_file(label)
    tmp_dir = ENV["TMPDIR"]
    tmp_dir = "/tmp" if tmp_dir.nil? || tmp_dir.empty? || !File.directory?(tmp_dir)
    loop do
      @temp_seq += 1
      path = File.join(tmp_dir, "mochi-open3-#{label}-#{Process.pid}-#{@temp_seq}")
      begin
        file = File.open(path, File::RDWR | File::CREAT | File::EXCL, 0o600)
        return [path, file]
      rescue Errno::EEXIST
        next
      end
    end
  end
  private_class_method :open_temp_file
end
