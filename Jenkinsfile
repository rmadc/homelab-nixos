// Checks for pull requests and for main.
// See README.md.
// Nothing here deploys.
pipeline {
  agent { label 'practice' }

  stages {
    stage('Checks') {
      parallel {
        // plain: Looks for mistakes in the small programs that run chores.
        stage('Check scripts') {
          steps {
            // Every shell script tracked by Git. If none is found, ShellCheck
            // gets no files and fails, so the check cannot pass without checking.
            sh "git ls-files -z -- '*.sh' | xargs -0 shellcheck"
          }
        }

        // plain: Makes sure the log collector's settings can be read.
        stage('Validate configs') {
          steps {
            // Alloy checks the syntax of each config. It does not run it.
            sh "git ls-files -z -- '*.alloy' | xargs -0 -n1 alloy validate --stability.level=experimental"
          }
        }
      }
    }
  }

  post {
    success {
      echo 'Pipeline passed.'
    }
    aborted {
      echo 'Pipeline was aborted before finishing.'
    }
    failure {
      echo 'Pipeline failed.'
    }
  }
}
