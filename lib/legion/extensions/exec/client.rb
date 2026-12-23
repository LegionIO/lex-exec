# frozen_string_literal: true

module Legion
  module Extensions
    module Exec
      class Client
        def initialize(base_path: Dir.pwd)
          @base_path = base_path
        end

        # Shell delegation
        def execute(command:, cwd: @base_path, **)
          Runners::Shell.execute(command: command, cwd: cwd, **)
        end

        def audit(**)
          Runners::Shell.audit(**)
        end

        # Git delegation
        def init(path: @base_path, **)
          Runners::Git.init(path: path)
        end

        def add(path: @base_path, **)
          Runners::Git.add(path: path, **)
        end

        def commit(path: @base_path, **)
          Runners::Git.commit(path: path, **)
        end

        def push(path: @base_path, **)
          Runners::Git.push(path: path, **)
        end

        def status(path: @base_path, **)
          Runners::Git.status(path: path)
        end

        def diff(path: @base_path, **)
          Runners::Git.diff(path: path, **)
        end

        def branch(path: @base_path, **)
          Runners::Git.branch(path: path, **)
        end

        def log(path: @base_path, **)
          Runners::Git.log(path: path, **)
        end

        def show(path: @base_path, **)
          Runners::Git.show(path: path, **)
        end

        def create_repo(**)
          Runners::Git.create_repo(**)
        end

        # Filesystem delegation
        def pwd(path: @base_path, **)
          Runners::Filesystem.pwd(path: path, **)
        end

        def ls(path: @base_path, **)
          Runners::Filesystem.ls(path: path, **)
        end

        def mkdir(path:, **)
          Runners::Filesystem.mkdir(path: path, **)
        end

        def touch(path:, **)
          Runners::Filesystem.touch(path: path, **)
        end

        def cat(path:, **)
          Runners::Filesystem.cat(path: path, **)
        end

        def head(path:, **)
          Runners::Filesystem.head(path: path, **)
        end

        def tail(path:, **)
          Runners::Filesystem.tail(path: path, **)
        end

        def wc(path:, **)
          Runners::Filesystem.wc(path: path, **)
        end

        def cp(source:, destination:, **)
          Runners::Filesystem.cp(source: source, destination: destination, **)
        end

        def mv(source:, destination:, **)
          Runners::Filesystem.mv(source: source, destination: destination, **)
        end

        def rm(path:, **)
          Runners::Filesystem.rm(path: path, **)
        end

        # Bundler delegation
        def install(path: @base_path, **)
          Runners::Bundler.install(path: path)
        end

        def exec_rspec(path: @base_path, **)
          Runners::Bundler.exec_rspec(path: path, **)
        end

        def verify_project(path: @base_path, **)
          Legion::Extensions::Exec::Runners::Bundler.verify_project(path: path)
        end

        def exec_rubocop(path: @base_path, **)
          Runners::Bundler.exec_rubocop(path: path, **)
        end
      end
    end
  end
end
