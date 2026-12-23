package sync

import (
	"bytes"
	"context"
	"crypto/hmac"
	"crypto/sha256"
	"crypto/tls"
	"encoding/hex"
	"encoding/xml"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/url"
	"sort"
	"strings"
	"time"
)

// s3Client is a zero-dependency AWS SigV4 S3-compatible client tailored for Cloudflare R2.
type s3Client struct {
	endpoint        string
	bucket          string
	region          string
	accessKeyID     string
	secretAccessKey string
	httpClient      *http.Client
}

func parseProxyURL(raw string) (*url.URL, error) {
	s := strings.TrimSpace(raw)
	if s == "" {
		return nil, nil
	}
	if !strings.Contains(s, "://") {
		s = "http://" + s
	}
	u, err := url.Parse(s)
	if err != nil || u.Host == "" {
		return nil, fmt.Errorf("代理地址格式无效，请填写如 127.0.0.1:7890")
	}
	switch strings.ToLower(u.Scheme) {
	case "http", "https", "socks5", "socks5h":
		return u, nil
	default:
		return nil, fmt.Errorf("不支持的代理协议 %q（仅支持 http/https/socks5）", u.Scheme)
	}
}

func newS3Client(endpoint, bucket, region, accessKeyID, secretAccessKey, proxyURL string) (*s3Client, error) {
	ep := strings.TrimSpace(endpoint)
	ep = strings.TrimRight(ep, "/")
	if ep == "" {
		return nil, fmt.Errorf("请填写 R2 Endpoint")
	}
	if !strings.HasPrefix(ep, "http://") && !strings.HasPrefix(ep, "https://") {
		ep = "https://" + ep
	}
	if _, err := url.Parse(ep); err != nil {
		return nil, fmt.Errorf("Endpoint 格式无效: %w", err)
	}
	bucket = strings.Trim(strings.TrimSpace(bucket), "/")
	if bucket == "" {
		return nil, fmt.Errorf("请填写 Bucket 名称")
	}
	accessKeyID = strings.TrimSpace(accessKeyID)
	secretAccessKey = strings.TrimSpace(secretAccessKey)
	if accessKeyID == "" || secretAccessKey == "" {
		return nil, fmt.Errorf("请填写 Access Key ID 和 Secret Access Key")
	}
	region = strings.TrimSpace(region)
	if region == "" {
		region = "auto"
	}
	proxyFunc := http.ProxyFromEnvironment
	if strings.TrimSpace(proxyURL) != "" {
		pu, err := parseProxyURL(proxyURL)
		if err != nil {
			return nil, err
		}
		if pu != nil {
			proxyFunc = http.ProxyURL(pu)
		}
	}
	transport := &http.Transport{
		Proxy: proxyFunc,
		DialContext: (&net.Dialer{
			Timeout:   10 * time.Second,
			KeepAlive: 30 * time.Second,
		}).DialContext,
		TLSHandshakeTimeout:   10 * time.Second,
		ResponseHeaderTimeout: 25 * time.Second,
		IdleConnTimeout:       30 * time.Second,
		MaxIdleConnsPerHost:   4,
		ForceAttemptHTTP2:     false,
		TLSNextProto:          make(map[string]func(string, *tls.Conn) http.RoundTripper),
	}
	return &s3Client{
		endpoint:        ep,
		bucket:          bucket,
		region:          region,
		accessKeyID:     accessKeyID,
		secretAccessKey: secretAccessKey,
		httpClient: &http.Client{
			Timeout:   45 * time.Second,
			Transport: transport,
		},
	}, nil
}

func (c *s3Client) objectURL(key string, query url.Values) string {
	cleanKey := strings.TrimLeft(key, "/")
	var b strings.Builder
	b.WriteString(c.endpoint)
	b.WriteByte('/')
	b.WriteString(awsURIEncode(c.bucket))
	if cleanKey != "" {
		b.WriteByte('/')
		b.WriteString(awsEncodePath(cleanKey))
	}
	if len(query) > 0 {
		b.WriteByte('?')
		b.WriteString(canonicalQuery(query))
	}
	return b.String()
}

func isTransientNetErr(err error) bool {
	if err == nil {
		return false
	}
	if errors.Is(err, io.EOF) || errors.Is(err, io.ErrUnexpectedEOF) {
		return true
	}
	msg := strings.ToLower(err.Error())
	return strings.Contains(msg, "eof") ||
		strings.Contains(msg, "connection reset") ||
		strings.Contains(msg, "broken pipe")
}

func (c *s3Client) doSigned(ctx context.Context, method, key string, query url.Values, body []byte, contentType string) (*http.Response, error) {
	fullURL := c.objectURL(key, query)
	payloadHash := sha256Hex(body)

	var lastErr error
	for attempt := 0; attempt < 3; attempt++ {
		var bodyReader io.Reader
		if len(body) > 0 {
			bodyReader = bytes.NewReader(body)
		}
		req, err := http.NewRequestWithContext(ctx, method, fullURL, bodyReader)
		if err != nil {
			return nil, err
		}
		if len(body) > 0 {
			req.ContentLength = int64(len(body))
			bodyCopy := body
			req.GetBody = func() (io.ReadCloser, error) {
				return io.NopCloser(bytes.NewReader(bodyCopy)), nil
			}
		}
		if contentType != "" {
			req.Header.Set("Content-Type", contentType)
		}
		if attempt > 0 {
			req.Close = true
		}

		now := time.Now().UTC()
		amzDate := now.Format("20060102T150405Z")
		dateStamp := now.Format("20060102")

		req.Header.Set("x-amz-date", amzDate)
		req.Header.Set("x-amz-content-sha256", payloadHash)

		host := req.URL.Host
		canonicalURI := "/" + awsURIEncode(c.bucket)
		if cleanKey := strings.TrimLeft(key, "/"); cleanKey != "" {
			canonicalURI += "/" + awsEncodePath(cleanKey)
		}
		canonicalQS := canonicalQuery(query)
		canonicalHeaders := fmt.Sprintf("host:%s\nx-amz-content-sha256:%s\nx-amz-date:%s\n", host, payloadHash, amzDate)
		signedHeaders := "host;x-amz-content-sha256;x-amz-date"

		canonicalReq := strings.Join([]string{
			method,
			canonicalURI,
			canonicalQS,
			canonicalHeaders,
			signedHeaders,
			payloadHash,
		}, "\n")

		credentialScope := fmt.Sprintf("%s/%s/s3/aws4_request", dateStamp, c.region)
		stringToSign := strings.Join([]string{
			"AWS4-HMAC-SHA256",
			amzDate,
			credentialScope,
			sha256Hex([]byte(canonicalReq)),
		}, "\n")

		signingKey := deriveSigningKey(c.secretAccessKey, dateStamp, c.region, "s3")
		signature := hex.EncodeToString(hmacSHA256(signingKey, []byte(stringToSign)))

		authHeader := fmt.Sprintf(
			"AWS4-HMAC-SHA256 Credential=%s/%s, SignedHeaders=%s, Signature=%s",
			c.accessKeyID, credentialScope, signedHeaders, signature,
		)
		req.Header.Set("Authorization", authHeader)

		resp, err := c.httpClient.Do(req)
		if err == nil {
			return resp, nil
		}
		lastErr = err
		if !isTransientNetErr(err) || ctx.Err() != nil {
			return nil, err
		}
		time.Sleep(time.Duration(attempt+1) * 300 * time.Millisecond)
	}
	return nil, lastErr
}

func (c *s3Client) PutObject(ctx context.Context, key string, data []byte, contentType string) error {
	if contentType == "" {
		contentType = "application/octet-stream"
	}
	resp, err := c.doSigned(ctx, http.MethodPut, key, nil, data, contentType)
	if err != nil {
		return err
	}
	defer func() {
		_, _ = io.Copy(io.Discard, io.LimitReader(resp.Body, 4096))
		resp.Body.Close()
	}()
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		msg, _ := io.ReadAll(io.LimitReader(resp.Body, 4096))
		return fmt.Errorf("S3 PUT %s 失败 (%d): %s", key, resp.StatusCode, strings.TrimSpace(string(msg)))
	}
	return nil
}

func (c *s3Client) GetObject(ctx context.Context, key string) ([]byte, bool, error) {
	resp, err := c.doSigned(ctx, http.MethodGet, key, nil, nil, "")
	if err != nil {
		return nil, false, err
	}
	defer resp.Body.Close()
	if resp.StatusCode == http.StatusNotFound {
		_, _ = io.Copy(io.Discard, io.LimitReader(resp.Body, 4096))
		return nil, false, nil
	}
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		msg, _ := io.ReadAll(io.LimitReader(resp.Body, 4096))
		return nil, false, fmt.Errorf("S3 GET %s 失败 (%d): %s", key, resp.StatusCode, strings.TrimSpace(string(msg)))
	}
	data, err := io.ReadAll(io.LimitReader(resp.Body, 32<<20))
	if err != nil {
		return nil, false, err
	}
	return data, true, nil
}

func (c *s3Client) HeadObject(ctx context.Context, key string) (bool, error) {
	resp, err := c.doSigned(ctx, http.MethodHead, key, nil, nil, "")
	if err != nil {
		return false, err
	}
	defer func() {
		_, _ = io.Copy(io.Discard, io.LimitReader(resp.Body, 4096))
		resp.Body.Close()
	}()
	if resp.StatusCode == http.StatusNotFound {
		return false, nil
	}
	if resp.StatusCode >= 200 && resp.StatusCode < 300 {
		return true, nil
	}
	return false, fmt.Errorf("S3 HEAD %s 失败 (%d)", key, resp.StatusCode)
}

func (c *s3Client) DeleteObject(ctx context.Context, key string) error {
	resp, err := c.doSigned(ctx, http.MethodDelete, key, nil, nil, "")
	if err != nil {
		return err
	}
	defer func() {
		_, _ = io.Copy(io.Discard, io.LimitReader(resp.Body, 4096))
		resp.Body.Close()
	}()
	if resp.StatusCode == http.StatusNotFound || (resp.StatusCode >= 200 && resp.StatusCode < 300) {
		return nil
	}
	msg, _ := io.ReadAll(io.LimitReader(resp.Body, 4096))
	return fmt.Errorf("S3 DELETE %s 失败 (%d): %s", key, resp.StatusCode, strings.TrimSpace(string(msg)))
}

type listBucketResultXML struct {
	IsTruncated           bool   `xml:"IsTruncated"`
	NextContinuationToken string `xml:"NextContinuationToken"`
	Contents              []struct {
		Key string `xml:"Key"`
	} `xml:"Contents"`
}

func (c *s3Client) ListObjects(ctx context.Context, prefix, startAfter string) ([]string, error) {
	var allKeys []string
	token := ""
	for page := 0; page < 50; page++ {
		q := url.Values{}
		q.Set("list-type", "2")
		if prefix != "" {
			q.Set("prefix", prefix)
		}
		if startAfter != "" && token == "" {
			q.Set("start-after", startAfter)
		}
		if token != "" {
			q.Set("continuation-token", token)
		}

		resp, err := c.doSigned(ctx, http.MethodGet, "", q, nil, "")
		if err != nil {
			return nil, err
		}
		body, readErr := io.ReadAll(io.LimitReader(resp.Body, 8<<20))
		resp.Body.Close()
		if readErr != nil {
			return nil, readErr
		}
		if resp.StatusCode < 200 || resp.StatusCode >= 300 {
			return nil, fmt.Errorf("S3 LIST 失败 (%d): %s", resp.StatusCode, strings.TrimSpace(string(body)))
		}
		var parsed listBucketResultXML
		if err := xml.Unmarshal(body, &parsed); err != nil {
			return nil, fmt.Errorf("解析 S3 列表响应失败: %w", err)
		}
		for _, item := range parsed.Contents {
			if item.Key != "" {
				allKeys = append(allKeys, item.Key)
			}
		}
		if !parsed.IsTruncated || parsed.NextContinuationToken == "" {
			break
		}
		token = parsed.NextContinuationToken
	}
	return allKeys, nil
}

func deriveSigningKey(secret, dateStamp, region, service string) []byte {
	kDate := hmacSHA256([]byte("AWS4"+secret), []byte(dateStamp))
	kRegion := hmacSHA256(kDate, []byte(region))
	kService := hmacSHA256(kRegion, []byte(service))
	return hmacSHA256(kService, []byte("aws4_request"))
}

func hmacSHA256(key, data []byte) []byte {
	m := hmac.New(sha256.New, key)
	m.Write(data)
	return m.Sum(nil)
}

func sha256Hex(data []byte) string {
	sum := sha256.Sum256(data)
	return hex.EncodeToString(sum[:])
}

func canonicalQuery(q url.Values) string {
	if len(q) == 0 {
		return ""
	}
	keys := make([]string, 0, len(q))
	for k := range q {
		keys = append(keys, k)
	}
	sort.Strings(keys)
	parts := make([]string, 0, len(keys))
	for _, k := range keys {
		vals := append([]string(nil), q[k]...)
		sort.Strings(vals)
		ek := awsURIEncode(k)
		for _, v := range vals {
			parts = append(parts, ek+"="+awsURIEncode(v))
		}
	}
	return strings.Join(parts, "&")
}

func awsEncodePath(p string) string {
	segs := strings.Split(p, "/")
	for i, seg := range segs {
		segs[i] = awsURIEncode(seg)
	}
	return strings.Join(segs, "/")
}

// awsURIEncode encodes according to AWS SigV4 RFC 3986 rules (space as %20, unreserved untouched).
func awsURIEncode(s string) string {
	var b strings.Builder
	b.Grow(len(s))
	for i := 0; i < len(s); i++ {
		c := s[i]
		if (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') ||
			c == '-' || c == '_' || c == '.' || c == '~' {
			b.WriteByte(c)
		} else {
			fmt.Fprintf(&b, "%%%02X", c)
		}
	}
	return b.String()
}
