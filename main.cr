# main.cr
# Crystal 1.18.2
#
# Build:
#   crystal build main.cr -o recurse
#
# Run:
#   crystal run main.cr -- [flags] [DIRS]
#
require "base64"
require "time"

VERSION = "0.2.0"

# --------------------------
# Config / constants
# --------------------------
# Default maximum file size to include (bytes). Files larger than this will be skipped unless you change the code.
DEFAULT_MAX_FILE_BYTES = 10 * 1024 * 1024 # 10 MB

# directories to ignore while walking
DEFAULT_IGNORE_DIRS = %w(.git node_modules .cache vendor .venv)

# compressors / archivers that are supported and the tool binary name to check for.
SUPPORTED_COMPRESSORS = {
  "xz"    => "xz",
  "gzip"  => "gzip",
  "bzip2" => "bzip2",
  "zip"   => "zip",
}

SUPPORTED_ARCHIVERS = {
  "tar" => "tar",
  "zip" => "zip",
  "7z"  => "7z",
}

# --------------------------
# Helpers
# --------------------------
def now_str
  Time.local.to_s("%Y-%m-%d %H:%M:%S %z")
end

def timestamp_compact
  Time.local.to_s("%Y%m%d%H%M%S")
end

def verbose_print(verbose : Bool, str : String)
  puts str if verbose
end

def die(msg : String, code : Int32 = 1)
  STDERR.puts "Error: #{msg}"
  exit code
end

# Run a shell command and capture combined stdout+stderr.
# Replace the existing run_cmd_capture function with this corrected version:
def run_cmd_capture(cmd_arr : Array(String), verbose : Bool = false) : Tuple(Int32, String)
  # Join with arguments quoted when necessary
  cmd_str = cmd_arr.map { |s| s.includes?(" ") ? "\"#{s}\"" : s }.join(" ")
  verbose_print(verbose, "running: #{cmd_str}")

  # Use Process.run instead of IO.popen
  output = IO::Memory.new
  error = IO::Memory.new

  begin
    # Run the command and capture both stdout and stderr
    status = Process.run("/bin/sh", args: ["-c", "#{cmd_str}"],
      output: output, error: error)

    # Combine stdout and stderr
    combined_output = output.to_s + error.to_s
    {status.exit_code, combined_output}
  rescue ex
    return {1, "Failed to spawn process: #{ex.message}"}
  end
end

# Check whether a given tool is available on PATH.
# Uses system(command, args_array) form so Crystal doesn't error with too many args.
# Replace the tool_available? function with this version:
def tool_available?(name : String) : Bool
  # Use Process.run to check if command exists
  output = IO::Memory.new
  error = IO::Memory.new

  Process.run("command", args: ["-v", name],
    output: output, error: error)

  return $?.success?
end

# robust absolute path check (POSIX + Windows drive letter)
def is_absolute(path : String) : Bool
  return true if path.starts_with?("/")
  return true if path =~ /\A[A-Za-z]:[\/\\]/
  false
end

# sanitize and ensure parent directories for an output path exist
def ensure_parent_dir(path : String, verbose : Bool = false)
  dir = File.dirname(path)
  return if dir == "." || dir.empty?
  unless File.directory?(dir)
    verbose_print(verbose, "Creating parent directory: #{dir}")
    begin
      Dir.mkdir_p(dir)
    rescue ex
      die("Failed to create directory #{dir}: #{ex.message.to_s}")
    end
  end
end

# Replace the file_within_size_limit? function with this more robust version:
def file_within_size_limit?(path : String, max_bytes : Int32) : Bool
  begin
    # Check if file exists and is accessible first
    return false unless File.exists?(path)
    return false unless File.file?(path)

    # Try to get file size
    sz = File.size(path)
    sz <= max_bytes
  rescue ex
    # If size cannot be determined, be conservative and skip the file
    false
  end
end

# --------------------------
# Options struct
# --------------------------
struct Options
  property directories : Array(String)
  property outputs : Array(String)
  property files : Array(String)      # globs
  property file_types : Array(String) # normalized extensions (".ts")
  property recursive : Bool
  property scrape : Bool
  property archive : String
  property compress : String
  property verbose : Bool
  property ignore_dirs : Array(String)
  property max_file_bytes : Int32

  def initialize
    @directories = [] of String
    @outputs = [] of String
    @files = [] of String
    @file_types = [] of String
    @recursive = true
    @scrape = false
    @archive = ""
    @compress = ""
    @verbose = false
    @ignore_dirs = DEFAULT_IGNORE_DIRS
    @max_file_bytes = DEFAULT_MAX_FILE_BYTES
  end
end

options = Options.new

# --------------------------
# CLI Parsing (enhanced)
# --------------------------
# --------------------------
# CLI Parsing (enhanced)
# --------------------------
i = 0
while i < ARGV.size
  a = ARGV[i]

  # Check for combined short options (e.g., -srvd)
  if a.starts_with?("-") && a.size > 2 && a != "--" && !a.starts_with?("--")
    # Handle combined short flags like -srvd
    flags = a[1..-1].chars

    flags.each do |flag|
      case flag
      when 's'
        options.scrape = true
      when 'r', 'R'
        options.recursive = true
      when 'v'
        options.verbose = true
      when 'd'
        # -d requires an argument, so it should be the last flag in the combination
        # and the argument should follow
        if flag == flags.last
          if i + 1 < ARGV.size && !ARGV[i + 1].starts_with?("-")
            i += 1
            options.directories = ARGV[i].split(",").map(&.strip)
          else
            die("Missing argument for -d/--directory")
          end
        else
          die("Invalid flag combination: -d must be the last flag when combined")
        end
      when 'o'
        # -o requires an argument
        if flag == flags.last
          if i + 1 < ARGV.size && !ARGV[i + 1].starts_with?("-")
            i += 1
            options.outputs = ARGV[i].split(",").map(&.strip)
          else
            die("Missing argument for -o/--output")
          end
        else
          die("Invalid flag combination: -o must be the last flag when combined")
        end
      when 'c'
        # -c requires an argument
        if flag == flags.last
          if i + 1 < ARGV.size && !ARGV[i + 1].starts_with?("-")
            i += 1
            options.compress = ARGV[i]
          else
            die("Option -c/--compress requires a parameter like X9 or xz9 or gzip9")
          end
        else
          die("Invalid flag combination: -c must be the last flag when combined")
        end
      when 'a'
        # -a can have optional argument
        if flag == flags.last
          if i + 1 < ARGV.size && !ARGV[i + 1].starts_with?("-")
            i += 1
            fmt = ARGV[i]
          else
            fmt = "tar"
          end
          options.archive = fmt.downcase
        else
          die("Invalid flag combination: -a must be the last flag when combined")
        end
      when 'f'
        # -f requires an argument
        if flag == flags.last
          if i + 1 < ARGV.size && !ARGV[i + 1].starts_with?("-")
            i += 1
            options.files = ARGV[i].split(",").map(&.strip)
          else
            die("Missing argument for -f/--file")
          end
        else
          die("Invalid flag combination: -f must be the last flag when combined")
        end
      when 'F'
        # -F requires an argument
        if flag == flags.last
          if i + 1 < ARGV.size && !ARGV[i + 1].starts_with?("-")
            i += 1
            options.file_types = ARGV[i].split(",").map { |s| s.strip.starts_with?(".") ? s.strip.downcase : ".#{s.strip.downcase}" }
          else
            die("Missing argument for -F/--file-type")
          end
        else
          die("Invalid flag combination: -F must be the last flag when combined")
        end
      else
        die("Unknown short flag: -#{flag} in combination #{a}")
      end
    end
    i += 1
    next
  end

  # Handle regular single flags
  case a
  when "-h", "--help"
    puts <<-HELP
recurse #{VERSION}
A recursive directory scraper that outputs file contents into one text file per entrypoint-directory.

Flags:
  -a, --archive [fmt]     : store outputs into an archive (fmt optional: zip | tar | 7z). Default: tar when -a provided without fmt.
  -c, --compress [fmt]    : compress outputs. Examples: X9 or xz9 (xz level 9), G9 or gzip9, B9 or bzip29, Z9 or zip9
  -d, --directory DIRS    : single or multiple comma-separated directories
  -f, --file PATTERNS     : files/globs to include (comma-separated, e.g. "*.vue,*.ts")
  -F, --file-type TYPES   : file extensions to include (comma-separated, e.g. ".ts,.vue")
  -o, --output FILES      : output file(s) comma-separated (one per directory). If missing defaults to <dir>.txt
  -r, --recursive         : recurse into subdirectories (default ON)
  -s, --scrape            : perform scraping (writes files). If omitted, runs a dry-run that prints what would be done.
  -v, --verbose           : verbose mode
  --ignore-dirs LIST      : comma-separated list of directory names to ignore (defaults: #{DEFAULT_IGNORE_DIRS.join(",")})
  --max-file-bytes BYTES  : skip files larger than this (default #{DEFAULT_MAX_FILE_BYTES} bytes)
  -V, --version           : print version
  -h, --help              : show this help

Examples:
  $ ./recurse -sr ./frontend -o frontend.txt
  $ ./recurse -s -d ./backend,./frontend -o backend.txt,frontend.txt
  $ ./recurse -Sd ./frontend/ -f "*.vue,*.ts,*.css" -cX9 -o ./frontend.txt.xz

HELP
    exit 0
  when "-V", "--version"
    puts VERSION
    exit 0
  when "-a", "--archive"
    fmt = ""
    if i + 1 < ARGV.size && !ARGV[i + 1].starts_with?("-")
      i += 1
      fmt = ARGV[i]
    else
      fmt = "tar"
    end
    options.archive = fmt.downcase
  when /^-a=.+/
    options.archive = a.split("=", 2)[1].downcase
  when "-c", "--compress"
    if i + 1 < ARGV.size && !ARGV[i + 1].starts_with?("-")
      i += 1
      options.compress = ARGV[i]
    else
      die("Option -c/--compress requires a parameter like X9 or xz9 or gzip9")
    end
  when /^-c=.+/
    options.compress = a.split("=", 2)[1]
  when "-d", "--directory"
    if i + 1 < ARGV.size
      i += 1
      options.directories = ARGV[i].split(",").map(&.strip)
    else
      die("Missing argument for -d/--directory")
    end
  when /^-d=.+/
    options.directories = a.split("=", 2)[1].split(",").map(&.strip)
  when "-f", "--file"
    if i + 1 < ARGV.size
      i += 1
      options.files = ARGV[i].split(",").map(&.strip)
    else
      die("Missing argument for -f/--file")
    end
  when /^-f=.+/
    options.files = a.split("=", 2)[1].split(",").map(&.strip)
  when "-F", "--file-type"
    if i + 1 < ARGV.size
      i += 1
      options.file_types = ARGV[i].split(",").map { |s| s.strip.starts_with?(".") ? s.strip.downcase : ".#{s.strip.downcase}" }
    else
      die("Missing argument for -F/--file-type")
    end
  when /^-F=.+/
    options.file_types = a.split("=", 2)[1].split(",").map { |s| s.strip.starts_with?(".") ? s.strip.downcase : ".#{s.strip.downcase}" }
  when "-o", "--output"
    if i + 1 < ARGV.size
      i += 1
      options.outputs = ARGV[i].split(",").map(&.strip)
    else
      die("Missing argument for -o/--output")
    end
  when /^-o=.+/
    options.outputs = a.split("=", 2)[1].split(",").map(&.strip)
  when "-r", "--recursive"
    options.recursive = true
  when "-R"
    options.recursive = true
  when "-s", "--scrape"
    options.scrape = true
  when "-v", "--verbose"
    options.verbose = true
  when "--ignore-dirs"
    if i + 1 < ARGV.size
      i += 1
      options.ignore_dirs = ARGV[i].split(",").map(&.strip)
    else
      die("Missing argument for --ignore-dirs")
    end
  when /^--ignore-dirs=.+/
    options.ignore_dirs = a.split("=", 2)[1].split(",").map(&.strip)
  when "--max-file-bytes"
    if i + 1 < ARGV.size
      i += 1
      begin
        options.max_file_bytes = ARGV[i].to_i
      rescue
        die("Invalid integer for --max-file-bytes: #{ARGV[i]}")
      end
    else
      die("Missing argument for --max-file-bytes")
    end
  when /^--max-file-bytes=.+/
    options.max_file_bytes = a.split("=", 2)[1].to_i
  else
    if a.starts_with?("-")
      die("Unknown flag: #{a}")
    else
      options.directories += a.split(",").map(&.strip)
    end
  end
  i += 1
end

# normalize directories: if empty -> fail
if options.directories.size == 0
  die("No directories provided. Use -d or pass directories as positional arguments.")
end

# normalize outputs: if fewer outputs than directories, derive defaults
if options.outputs.empty?
  options.outputs = options.directories.map do |d|
    base = File.basename(d.ends_with?("/") ? d[0, d.size - 1] : d)
    "#{base}.txt"
  end
else
  if options.outputs.size < options.directories.size
    if options.outputs.size == 1
      first = options.outputs.first
      if first.includes?("%s")
        options.outputs = options.directories.map { |d| sprintf(first, File.basename(d)) }
      else
        options.outputs = options.directories.map_with_index { |d, idx|
          suffix = File.basename(d).empty? ? idx.to_s : File.basename(d)
          ext = File.extname(first)
          name = ext.empty? ? first : first[0, first.size - ext.size]
          "#{name}_#{suffix}#{ext}"
        }
      end
    else
      while options.outputs.size < options.directories.size
        d = options.directories[options.outputs.size]
        base = File.basename(d)
        options.outputs << "#{base}.txt"
      end
    end
  elsif options.outputs.size > options.directories.size
    die("More outputs specified than directories.")
  end
end

# --------------------------
# Traversal & matching (robust)
# --------------------------
def collect_files_for_entrypoint(entrypoint : String, files_globs : Array(String), file_types : Array(String), recursive : Bool, ignore_dirs : Array(String), verbose : Bool)
  found = [] of String
  base = File.realpath(entrypoint) rescue nil
  unless base
    raise "Unable to resolve directory: #{entrypoint}"
  end
  unless File.directory?(base)
    raise "'#{entrypoint}' is not a directory."
  end

  # If explicit globs provided, evaluate relative to entrypoint
  if files_globs.size > 0
    files_globs.each do |pattern|
      pat = pattern
      glob =
        if !is_absolute(pat)
          if recursive
            File.join(base, "**", pat)
          else
            File.join(base, pat)
          end
        else
          pat
        end

      begin
        Dir.glob(glob) do |path|
          next if File.directory?(path)
          found << path
        end
      rescue ex
        verbose_print(verbose, "Warning: failed glob '#{glob}': #{ex.message.to_s}")
      end
    end
  else
    # Walk tree manually with ignore list
    stack = [base]
    while stack.size > 0
      path = stack.shift
      begin
        Dir.each_child(path) do |entry|
          next if entry == "." || entry == ".."
          full = File.join(path, entry)
          # if a directory in ignore list, skip
          if File.directory?(full)
            next if ignore_dirs.includes?(entry)
            if recursive
              stack << full
            end
          else
            found << full
          end
        end
      rescue ex
        verbose_print(verbose, "Warning: cannot read directory #{path}: #{ex.message.to_s}")
      end
    end
  end

  # filter by file_types if provided
  if file_types.size > 0
    lowered = file_types.map(&.downcase)
    found = found.select { |p| lowered.includes?(File.extname(p).downcase) }
  end

  found = found.uniq.sort
  verbose_print(verbose, "[collect] entrypoint=#{entrypoint} matched #{found.size} files")
  found
end

# Replace the read_file_safe function with this more robust version:
def read_file_safe(path : String, verbose : Bool = false) : Tuple(String, Bool)
  # First check if file exists and is accessible
  begin
    unless File.exists?(path)
      verbose_print(verbose, "Warning: file does not exist: #{path}")
      return {"[FILE NOT FOUND: #{path}]", false}
    end

    unless File::Info.readable?(path)
      verbose_print(verbose, "Warning: file not readable: #{path}")
      return {"[FILE NOT READABLE: #{path}]", false}
    end

    # Check if it's a regular file (not a directory, symlink, etc.)
    unless File.file?(path)
      verbose_print(verbose, "Warning: not a regular file: #{path}")
      return {"[NOT A REGULAR FILE: #{path}]", false}
    end
  rescue ex
    verbose_print(verbose, "Warning: error accessing file #{path}: #{ex.message.to_s}")
    return {"[ERROR ACCESSING FILE: #{ex.message.to_s}]", false}
  end

  begin
    # Use File.open with error handling instead of File.read
    contents = File.open(path, "r") do |file|
      file.gets_to_end
    end

    # detect obvious binary by presence of NUL byte
    if contents.includes?("\0")
      begin
        b64 = Base64.strict_encode(contents)
        marker = "[BASE64_ENCODED_BINARY_CONTENT]"
        return {"#{marker}\n#{b64}\n", false}
      rescue ex
        verbose_print(verbose, "Warning: failed base64-encoding #{path}: #{ex.message.to_s}")
        return {"[UNREADABLE BINARY FILE: #{ex.message.to_s}]", false}
      end
    end

    {contents, true}
  rescue ex : IO::EOFError
    verbose_print(verbose, "Warning: EOF error reading file #{path}: #{ex.message.to_s}")
    return {"[EOF ERROR READING FILE: #{path}]", false}
  rescue ex : IO::Error
    verbose_print(verbose, "Warning: IO error reading file #{path}: #{ex.message.to_s}")
    return {"[IO ERROR READING FILE: #{ex.message.to_s}]", false}
  rescue ex
    verbose_print(verbose, "Warning: failed reading file #{path}: #{ex.message.to_s}")
    return {"[UNREADABLE FILE: #{ex.message.to_s}]", false}
  end
end

# --------------------------
# Main scraping per entrypoint
# --------------------------
results = [] of Hash(String, String | Int32)

# Replaced each_with_index to a simple index loop to avoid the instantiation error in some compile contexts.
idx = 0
while idx < options.directories.size
  entry = options.directories[idx]
  out_path = options.outputs[idx] || "#{File.basename(entry.ends_with?("/") ? entry[0, entry.size - 1] : entry)}.txt"

  verbose_print(options.verbose, "Processing entrypoint '#{entry}' -> '#{out_path}'")
  begin
    files = collect_files_for_entrypoint(entry, options.files, options.file_types, options.recursive, options.ignore_dirs, options.verbose)
  rescue ex
    die(ex.message.to_s)
  end

  results << {"entry" => entry, "output" => out_path, "files_count" => files.size}

  if !options.scrape
    puts "DRY RUN: would write #{files.size} files from '#{entry}' to '#{out_path}'"
    idx += 1
    next
  end

  # Build output in memory, skipping unreadable/huge files with messages.
  sb = String.build do |s|
    s << "// Generated by recurse #{VERSION} at #{now_str}\n"
    begin
      s << "// Entry: #{File.realpath(entry)}\n\n"
    rescue
      s << "// Entry: #{entry} (realpath failed)\n\n"
    end
    # In the main scraping loop, replace the file processing section with this:
    files.each do |f|
      # skip if too large
      unless file_within_size_limit?(f, options.max_file_bytes)
        s << "// SKIPPED (too large) PWD: #{File.realpath(File.dirname(f)) rescue File.dirname(f)}\n"
        s << "// SKIPPED FILE: #{File.basename(f)}\n"
        s << "// NOTE: file size exceeds #{options.max_file_bytes} bytes\n\n"
        next
      end

      s << "// PWD OF FILE\n"
      s << (File.realpath(File.dirname(f)) rescue File.dirname(f)) << "\n"
      s << "// FILE NAME\n"
      s << File.basename(f) << "\n\n"

      content, is_text = read_file_safe(f, options.verbose)
      s << content << "\n\n"
      s << "// END OF FILE\n\n"
    end
  end

  # ensure parent directory exists for output
  ensure_parent_dir(out_path, options.verbose)

  # write to disk
  begin
    File.write(out_path, sb)
    verbose_print(options.verbose, "Wrote output #{out_path} with #{files.size} entries")
  rescue ex
    die("Failed writing to output '#{out_path}': #{ex.message.to_s}")
  end

  idx += 1
end

# --------------------------
# Compression & Archiving
# --------------------------
# Helper parse compression flag like X9 or xz9 -> ("xz", 9)
def parse_compress_flag(c : String) : Tuple(String, Int32)
  if c =~ /\A([A-Za-z]+)[\:\-]?(\d+)\z/
    {$1.downcase, $2.to_i}
  elsif c =~ /\A([A-Za-z])(\d)\z/
    mapping = {"x" => "xz", "g" => "gzip", "b" => "bzip2", "z" => "zip"}
    key = $1.downcase
    {mapping.fetch(key, key), $2.to_i}
  else
    {c.downcase, 0}
  end
end

if options.compress && options.compress.size > 0
  parsed_format, parsed_level = parse_compress_flag(options.compress)
  verbose_print(options.verbose, "Compress: format=#{parsed_format} level=#{parsed_level}")

  # check tool availability
  tool = SUPPORTED_COMPRESSORS[parsed_format] || parsed_format
  unless tool_available?(tool)
    die("Compression tool '#{tool}' not found in PATH. Cannot compress.")
  end

  options.outputs.each do |out_file|
    unless File.exists?(out_file)
      verbose_print(options.verbose, "Skipping compression for missing file #{out_file}")
      next
    end

    case parsed_format
    when "xz"
      args = ["xz"]
      args << "-#{parsed_level}" if parsed_level > 0
      args << out_file
      code, out = run_cmd_capture(args, options.verbose)
      if code != 0
        die("xz compression failed for #{out_file}: #{out}")
      end
      verbose_print(options.verbose, "Compressed #{out_file} -> #{out_file}.xz")
    when "gzip"
      args = ["gzip"]
      args << "-#{parsed_level}" if parsed_level > 0
      args << out_file
      code, out = run_cmd_capture(args, options.verbose)
      if code != 0
        die("gzip compression failed for #{out_file}: #{out}")
      end
      verbose_print(options.verbose, "Compressed #{out_file} -> #{out_file}.gz")
    when "bzip2"
      args = ["bzip2"]
      args << "-#{parsed_level}" if parsed_level > 0
      args << out_file
      code, out = run_cmd_capture(args, options.verbose)
      if code != 0
        die("bzip2 compression failed for #{out_file}: #{out}")
      end
      verbose_print(options.verbose, "Compressed #{out_file} -> #{out_file}.bz2")
    when "zip"
      zipname = "#{out_file}.zip"
      args = ["zip", "-j", zipname, out_file]
      code, out = run_cmd_capture(args, options.verbose)
      if code != 0
        die("zip creation failed for #{out_file}: #{out}")
      end
      verbose_print(options.verbose, "Created #{zipname}")
    else
      die("Unsupported compression format '#{parsed_format}'")
    end
  end
end

# Archive all outputs
if options.archive && options.archive.size > 0
  fmt = options.archive.downcase
  arch_tool = SUPPORTED_ARCHIVERS[fmt] || fmt
  unless tool_available?(arch_tool)
    die("Archive tool '#{arch_tool}' not found in PATH. Cannot create archive.")
  end

  archive_name =
    case fmt
    when "tar"
      "recurse_outputs_#{timestamp_compact}.tar"
    when "zip"
      "recurse_outputs_#{timestamp_compact}.zip"
    when "7z", "7zip"
      "recurse_outputs_#{timestamp_compact}.7z"
    else
      die("Unsupported archive format '#{fmt}'.")
    end

  args =
    case fmt
    when "tar"
      ["tar", "-cf", archive_name] + options.outputs
    when "zip"
      ["zip", "-j", archive_name] + options.outputs
    when "7z", "7zip"
      ["7z", "a", archive_name] + options.outputs
    else
      [] of String
    end

  code, out = run_cmd_capture(args, options.verbose)
  if code != 0
    die("Archive creation failed: #{out}")
  end
  verbose_print(options.verbose, "Created archive #{archive_name}")
end

# Final report
puts ""
if !options.scrape
  puts "DRY RUN complete. No files were written. Use -s to perform scrape/write."
else
  puts "Scrape complete."
  options.outputs.each do |out_file|
    size = File.exists?(out_file) ? File.size(out_file) : 0
    puts " - #{out_file} (#{size} bytes)"
  end
  puts "Compression requested: #{options.compress}" if options.compress && options.compress.size > 0
  puts "Archive requested: #{options.archive}" if options.archive && options.archive.size > 0
end
