function impersonate --description 'Open Fish as another user with a snapshot of your shell setup'
    if test (count $argv) -eq 1; and contains -- $argv[1] -h --help
        printf '%s\n' 'Usage: impersonate USER' '' \
            'Open a nested Fish session as USER with your functions, completions,' \
            'abbreviations, key bindings, PATH, and appearance settings.' \
            'The target keeps its own HOME, credentials, and history.' \
            'Use exit or Ctrl+D to return. Requires sudo permission to run Fish as USER.'
        return 0
    end
    if test (count $argv) -ne 1; or string match -q -- '-*' "$argv[1]"; or test -z "$argv[1]"
        printf 'Usage: impersonate USER\n' >&2
        return 2
    end
    if not status is-interactive
        printf 'impersonate: run this from an interactive Fish session.\n' >&2
        return 2
    end
    if set -q __impersonate_user
        printf 'impersonate: exit the current impersonation session before switching users.\n' >&2
        return 2
    end
    if not command id -u -- "$argv[1]" >/dev/null 2>&1
        printf 'impersonate: unknown user: %s\n' "$argv[1]" >&2
        return 1
    end
    if not command -q sudo
        printf 'impersonate: sudo is required.\n' >&2
        return 1
    end

    set -l target $argv[1]
    set -l fish_binary (status fish-path)
    set -l bundle (command mktemp -d)
    or return 1
    command chmod 700 "$bundle"
    command mkdir "$bundle/functions" "$bundle/completions"
    or begin
        command rm -rf -- "$bundle"
        return 1
    end

    # Copy in reverse search order so the first path keeps its normal precedence.
    # Only copy Fish code, never history, universal variables, or startup secrets.
    for kind in functions completions
        set -l paths $fish_function_path
        if test "$kind" = completions
            set paths $fish_complete_path
        end
        for directory in $paths[-1..1]
            set -l files
            for file in "$directory/"*.fish
                # Ignore stale plugin symlinks, as Fish's autoloader does.
                test -f "$file"; or continue
                set -a files "$file"
            end
            # Batch copies instead of starting a process for every Fish file.
            # Bound each batch to stay below platform argument-size limits.
            while set -q files[1]
                command cp -L -- $files[1..128] "$bundle/$kind/"
                or begin
                    printf 'impersonate: could not copy %s from %s\n' "$kind" "$directory" >&2
                    command rm -rf -- "$bundle"
                    return 1
                end
                set -e files[1..128]
            end
        end
    end

    # Hiding autoload paths lists only functions already loaded in this shell.
    # This avoids running arbitrary autoload files while making the snapshot.
    functions fish_prompt >/dev/null
    set -l loaded
    begin
        set -l fish_function_path
        set loaded (functions --all --names)
    end
    functions $loaded >"$bundle/loaded.fish"
    abbr --show >"$bundle/abbreviations.fish"
    bind --user >"$bundle/bindings.fish"
    # Older Fish versions print unquoted wildcard path patterns. Tokenize
    # without evaluation, then quote every argument before replaying the code.
    complete | while read --tokenize --array tokens
        string join ' ' -- (string escape -- $tokens)
    end >"$bundle/loaded-completions.fish"

    # Deliberately allowlist settings instead of exporting the caller's environment.
    # Quote each list element as Fish code, including spaces and metacharacters.
    begin
        for name in PATH EDITOR VISUAL PREFERRED_EDITOR fish_key_bindings \
                (set --names | string match --regex --entire '^(fish_color_|fish_pager_color_|THEME_|theme_|fzf_|pisces_|__done_|__fish_prompt_hide_|__fish_prompt_kubernetes_home_mode$)')
            if set -q $name
                printf 'set -g %s' "$name"
                for value in $$name
                    printf ' %s' (string escape -- "$value")
                end
                printf '\n'
            end
        end
        printf 'set -gx PATH $PATH\n'
        printf 'for name in EDITOR VISUAL PREFERRED_EDITOR; if set -q $name; set -gx $name $$name; end; end\n'
        printf 'set -g __impersonate_from %s\n' (string escape -- (command id -un))
        printf 'set -g __impersonate_cwd %s\n' (string escape -- "$PWD")
    end >"$bundle/settings.fish"

    printf '%s\n' '
set -g __impersonate_bundle (path dirname (status filename))
# --no-config also enables private mode. Restore normal target-user history
# before loading prompt helpers that merge history on every prompt.
set -e fish_private_mode
set -g fish_history fish
set -g fish_function_path "$__impersonate_bundle/functions" $fish_function_path
set -g fish_complete_path "$__impersonate_bundle/completions" $fish_complete_path
source "$__impersonate_bundle/settings.fish"
source "$__impersonate_bundle/loaded.fish"
source "$__impersonate_bundle/abbreviations.fish"
source "$__impersonate_bundle/loaded-completions.fish"

# The copied z directory-change hook requires a data file. Without Z_DATA its
# awk command reads from the terminal and blocks cd. Use target-owned state.
if functions -q __z_on_variable_pwd
    set -g Z_DATA_DIR "$HOME/.local/share/z"
    set -g Z_DATA "$Z_DATA_DIR/data"
    if not command mkdir -p -- "$Z_DATA_DIR" 2>/dev/null; or not test -w "$Z_DATA_DIR"; or begin; test -e "$Z_DATA"; and not test -w "$Z_DATA"; end
        set -g Z_DATA_DIR "$__impersonate_bundle/z"
        set -g Z_DATA "$Z_DATA_DIR/data"
        command mkdir -p -- "$Z_DATA_DIR"
    end
    if not test -e "$Z_DATA"
        command touch -- "$Z_DATA"
    end
    set -g Z_EXCLUDE "^"(string escape --style=regex -- "$HOME")"\$"
    set -g Z_CMD z
    set -g ZO_CMD zo
end

# Restore the live bindings rather than rerunning home-specific plugin loaders.
function fish_user_key_bindings
    source "$__impersonate_bundle/bindings.fish"
end
if set -q fish_key_bindings; and functions -q -- "$fish_key_bindings"
    $fish_key_bindings
end
fish_user_key_bindings
set -g __impersonate_user (command id -un)
# Cached prompt identity must be recomputed for the new effective user.
set -e __fish_prompt_char
set -e current_user
set -g __fish_prompt_hide_known_users off
if functions -q __fish_prompt_user_host_segment
    # Keep the theme layout intact and show the switch in its username segment.
    functions --copy __fish_prompt_user_host_segment __impersonate_original_user_host_segment
    function __fish_prompt_user_host_segment
        set -l labels "$argv[5]"
        set -l active "$argv[4]"
        set -l origin (set_color 87afff)
        set -l reset (set_color normal)
        set argv[1] "$labels""as $active$__impersonate_user$reset$labels from $origin$__impersonate_from$reset"
        __impersonate_original_user_host_segment $argv
    end
else
    # Other themes still need a visible impersonation indicator.
    functions --copy fish_prompt __impersonate_original_prompt
    function fish_prompt
        set -l previous_status $status
        set_color yellow
        printf "[as %s] " "$__impersonate_user"
        set_color normal
        function __impersonate_restore_status
            return $argv[1]
        end
        __impersonate_restore_status $previous_status
        __impersonate_original_prompt
    end
end
# Share the working directory when accessible; otherwise use the target home.
if not cd -- "$__impersonate_cwd" 2>/dev/null
    cd -- "$HOME"; or cd /
end
printf "Impersonating %s. Use exit or Ctrl+D to return.\n" "$__impersonate_user"
' >"$bundle/init.fish"

    # Stream the bundle across the user boundary. The target creates its own
    # private directory, so the caller home never needs broader permissions.
    set -l runner '
umask 077
set -l session (command mktemp -d)
or exit 1
function __impersonate_cleanup --on-event fish_exit --inherit-variable session
    command rm -rf -- "$session"
end
command tar -xf - -C "$session"
or exit 1
set -e SUDO_USER SUDO_UID SUDO_GID SUDO_COMMAND
set -gx USER (command id -un)
set -gx LOGNAME $USER
set -gx SHELL (status fish-path)
set -l init "source "(string escape -- "$session/init.fish")
set -l fish_binary (status fish-path)
command "$fish_binary" --no-config --interactive --init-command "$init" </dev/tty
exit $status
'
    command tar -cf - -C "$bundle" . | command sudo -H -u "$target" -- \
        /usr/bin/env -u XDG_CONFIG_HOME -u XDG_DATA_HOME -u XDG_CACHE_HOME -u XDG_STATE_HOME \
        -u fish_history -u fish_function_path -u fish_complete_path \
        "$fish_binary" --no-config -c "$runner"
    set -l results $pipestatus
    command rm -rf -- "$bundle"
    if test "$results[2]" -ne 0
        return $results[2]
    end
    return $results[1]
end
