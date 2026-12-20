defmodule Buckets.Adapters.AzureBlob do
  @moduledoc """
  Adapter for Azure Blob Storage.

  This adapter uses only `:req` as a dependency. It authorizes every request, and every
  signed URL, with a service SAS (shared access signature) made from the account key.

  ## Configuration

      config :my_app, MyApp.Cloud,
        adapter: Buckets.Adapters.AzureBlob,
        bucket: "my-container",
        account_name: System.fetch_env!("AZURE_STORAGE_ACCOUNT"),
        account_key: System.fetch_env!("AZURE_STORAGE_KEY")

  To use Azurite, or a cloud that is not the global Azure cloud, set `:endpoint_url`:

      config :my_app, MyApp.Cloud,
        adapter: Buckets.Adapters.AzureBlob,
        bucket: "my-container",
        account_name: "devstoreaccount1",
        account_key: System.fetch_env!("AZURE_STORAGE_KEY"),
        endpoint_url: "http://127.0.0.1:10000/devstoreaccount1"

  ## Required Options

  - `:bucket` - The name of the container, which must exist
  - `:account_name` - The name of the storage account
  - `:account_key` - The base64 encoded key of the storage account

  ## Optional Options

  - `:endpoint_url` - The URL of the blob service, including the account name for Azurite
    (defaults to `https://<account_name>.blob.core.windows.net`)
  - `:path` - Base path within the container
  - `:uploader` - Uploader configuration for direct uploads, `"AzureBlob"` for the
    uploader in the guide

  ## Signed URLs

  Signed URLs expire after 1 hour for downloads and 15 minutes for uploads. Use
  `:expires_in` to set a different expiration, in seconds:

      {:ok, signed_url} = MyApp.Cloud.url(object, expires_in: 300)

  ## Direct Uploads

  Browsers must send the header `x-ms-blob-type: BlockBlob` with their upload, and the
  storage account needs CORS rules that allow it. See
  [Direct Uploads with LiveView](guides/howtos/direct-uploads-liveview.md).

  ## Limitations

  - Accounts that do not allow shared key authorization, or that have a SAS expiration policy
    with the action `Block`, are not supported.
  - Containers are not created.
  - A single put or copy can handle up to 5,000 MiB.
  - The requests of this adapter carry their signature in the URL, so a URL that is recorded,
    for example by an APM tool, can be used for 15 minutes.

  ## Supervision

  This adapter does not require any supervised processes. You do not need to add Cloud modules
  using this adapter to your supervision tree.
  """
  @behaviour Buckets.Adapter

  alias Buckets.Object
  alias Buckets.Adapters.AzureBlob.SAS

  # How long the signed URLs for the requests of this adapter are valid for
  @request_expires_in 900

  @impl true
  def validate_config(config) do
    validate_result =
      Keyword.validate(config, [
        :adapter,
        :bucket,
        :path,
        :uploader,
        :account_name,
        :account_key,
        :endpoint_url
      ])

    with {:ok, config} <- validate_result do
      Buckets.Adapter.validate_required(config, [:bucket, :account_name, :account_key])
    end
  end

  @impl true
  def put(%Buckets.Object{} = object, remote_path, config) do
    data = Object.read!(object)
    content_type = object.metadata[:content_type] || "application/octet-stream"

    with {:ok, _body} <-
           put_blob(config, remote_path, data, [{"content-type", content_type}]) do
      {:ok, %{}}
    end
  end

  @impl true
  def get(remote_path, config) do
    config
    |> sign_url(remote_path, "r")
    |> request(:get)
  end

  # Put Blob From URL, which copies on the server
  @impl true
  def copy(source_path, destination_path, config) do
    source_url = sign_url(config, source_path, "r")

    with {:ok, _body} <-
           put_blob(config, destination_path, "", [{"x-ms-copy-source", source_url}]) do
      {:ok, %{}}
    end
  end

  @impl true
  def delete(remote_path, config) do
    with {:ok, _body} <- config |> sign_url(remote_path, "d") |> request(:delete) do
      {:ok, %{}}
    end
  end

  @impl true
  def url(remote_path, config) do
    {permissions, default_expires_in} =
      if config[:for_upload] == true, do: {"cw", 900}, else: {"r", 3600}

    signed_url =
      SAS.sign_url(
        config,
        remote_path,
        permissions,
        expires_at(config[:expires_in] || default_expires_in)
      )

    location = %Buckets.Location{path: remote_path, config: config}
    {:ok, %Buckets.SignedURL{url: signed_url, location: location}}
  end

  ## Private

  defp put_blob(config, remote_path, body, headers) do
    config
    |> sign_url(remote_path, "cw")
    |> request(:put, body: body, headers: [{"x-ms-blob-type", "BlockBlob"} | headers])
  end

  defp sign_url(config, remote_path, permissions) do
    SAS.sign_url(config, remote_path, permissions, expires_at(@request_expires_in))
  end

  defp expires_at(seconds), do: DateTime.add(DateTime.utc_now(), seconds, :second)

  defp request(url, method, opts \\ []) do
    case Req.request([method: method, url: url, raw: true] ++ opts) do
      {:ok, %{status: status, body: body}} when status in 200..299 ->
        {:ok, body}

      {:ok, %{status: 404}} ->
        {:error, :not_found}

      {:ok, %{status: status, body: body}} ->
        {:error, {:http_error, status, body}}

      {:error, reason} ->
        {:error, {:request_failed, reason}}
    end
  end
end
