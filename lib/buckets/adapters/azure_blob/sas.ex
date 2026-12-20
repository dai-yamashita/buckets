defmodule Buckets.Adapters.AzureBlob.SAS do
  @moduledoc """
  Service SAS (shared access signature) URLs for blobs in Azure Blob Storage.

  A SAS URL authorizes one kind of operation on one blob until it expires. The adapter
  uses them for its own requests and hands them out as signed URLs.
  """

  # The version decides which fields are signed, so it is not an option
  @version "2020-12-06"

  @doc """
  Returns the URL of the blob at `remote_path` with a SAS that grants `permissions`
  until `expires_at`.

  `permissions` are the letters of the SAS permissions, such as `"r"` to read, `"cw"` to
  create and write, or `"d"` to delete. `config` needs `:bucket`, `:account_name` and
  `:account_key`, and may have `:endpoint_url`, which defaults to
  `https://<account_name>.blob.core.windows.net`.
  """
  @spec sign_url(Keyword.t(), String.t(), String.t(), DateTime.t()) :: String.t()
  def sign_url(config, remote_path, permissions, expires_at) do
    container = Keyword.fetch!(config, :bucket)
    account_name = Keyword.fetch!(config, :account_name)
    account_key = Keyword.fetch!(config, :account_key)
    endpoint_url = config[:endpoint_url] || "https://#{account_name}.blob.core.windows.net"
    endpoint_url = String.trim_trailing(endpoint_url, "/")

    expiry = expires_at |> DateTime.truncate(:second) |> DateTime.to_iso8601()

    string_to_sign =
      [
        signed_permissions: permissions,
        signed_start: "",
        signed_expiry: expiry,
        canonicalized_resource: "/blob/#{account_name}/#{container}/#{remote_path}",
        signed_identifier: "",
        signed_ip: "",
        signed_protocol: "",
        signed_version: @version,
        signed_resource: "b",
        signed_snapshot_time: "",
        signed_encryption_scope: "",
        response_cache_control: "",
        response_content_disposition: "",
        response_content_encoding: "",
        response_content_language: "",
        response_content_type: ""
      ]
      |> Keyword.values()
      |> Enum.join("\n")

    hash =
      :crypto.mac(
        :hmac,
        :sha256,
        Base.decode64!(account_key, ignore: :whitespace),
        string_to_sign
      )

    signature = Base.encode64(hash)

    query =
      URI.encode_query(sv: @version, se: expiry, sr: "b", sp: permissions, sig: signature)

    "#{endpoint_url}/#{container}/#{encode_path(remote_path)}?#{query}"
  end

  # The signature is made over the name as it is, but the URL needs it percent-encoded.
  defp encode_path(path), do: URI.encode(path, &(&1 == ?/ or URI.char_unreserved?(&1)))
end
